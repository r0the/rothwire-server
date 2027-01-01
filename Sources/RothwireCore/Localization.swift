import Foundation

/// The languages supported by the graphical application.
///
/// The persisted status format keeps the original German source strings. The
/// app applies the selected language at its boundary; the CLI applies English
/// at its output boundary, including daemon-provided check and event text.
public enum AppLanguage: String, CaseIterable, Sendable {
    case german
    case english

    /// English system locales select English; all other locales select German.
    public static var system: AppLanguage {
        let preferred = Locale.preferredLanguages.first ?? Locale.current.identifier
        let code = preferred.split(separator: "-", maxSplits: 1).first?.lowercased() ?? ""
        return code == "en" ? .english : .german
    }

    /// Native language names are useful in a language picker in either UI language.
    public var displayName: String {
        switch self {
        case .german: return "Deutsch"
        case .english: return "English"
        }
    }
}

/// Applies the app's German source strings to the selected language.
///
/// Check results are produced by the daemon in German for compatibility with the
/// status file. This type creates a localized copy for SwiftUI or the English CLI
/// without mutating the daemon's snapshot.
public struct AppLocalizer: Sendable {
    public let language: AppLanguage

    public init(language: AppLanguage) {
        self.language = language
    }

    /// Translates a source string and replaces sequential `%@` placeholders.
    /// Keeping placeholders in the source makes both translations easy to audit.
    public func text(_ source: String, _ arguments: String...) -> String {
        text(source, arguments: arguments)
    }

    public func text(_ source: String, arguments: [String]) -> String {
        var result = Self.translate(source, language: language)
        for argument in arguments {
            guard let range = result.range(of: "%@") else { break }
            result.replaceSubrange(range, with: argument)
        }
        return result
    }

    public func optionalText(_ source: String?) -> String? {
        guard let source else { return nil }
        return text(source)
    }

    public func check(_ check: CheckResult) -> CheckResult {
        var copy = check
        copy.title = text(check.title)
        copy.desired = text(check.desired)
        if check.id == "wg.endpoint" && !check.actual.hasPrefix("nicht ermittelbar") {
            // Endpoint displays contain a hostname followed by a source label.
            // Translate only the label, never the user-provided hostname.
            copy.actual = Self.localizeEndpointCapture(check.actual)
        } else {
            copy.actual = text(check.actual)
        }
        copy.hint = check.hint.map { text($0) }
        return copy
    }

    public static func translate(_ source: String, language: AppLanguage) -> String {
        guard language == .english else { return source }
        if let translated = translations[source] {
            return translated
        }

        // Dynamic check values are still useful when they contain usernames,
        // addresses, paths, versions, or counts. Translate known sentence patterns
        // first, then known phrases embedded in a larger diagnostic message.
        if let template = applyTemplateTranslations(source) {
            // Phrase replacement is for the static sentence only. Captures are
            // restored afterwards so a username such as "Benutzer" is not changed.
            var result = applyPhraseTranslations(template.text)
            for (marker, value) in template.replacements {
                result = result.replacingOccurrences(of: marker, with: value)
            }
            return result
        }
        return applyPhraseTranslations(applyDynamicPatterns(source))
    }

    private static func applyPhraseTranslations(_ source: String) -> String {
        var result = source
        for german in phraseTranslations.keys.sorted(by: { $0.count > $1.count }) {
            if let english = phraseTranslations[german] {
                result = result.replacingOccurrences(of: german, with: english)
            }
        }
        return result
    }

    private struct TemplateTranslation {
        let text: String
        let replacements: [(String, String)]
    }

    /// Matches an interpolated German source against a template containing
    /// `%@` placeholders and applies the corresponding English template.
    private static func applyTemplateTranslations(_ source: String) -> TemplateTranslation? {
        let templates = translations.filter { $0.key.contains("%@") }.sorted { lhs, rhs in
            if lhs.key.count == rhs.key.count { return lhs.key < rhs.key }
            return lhs.key.count > rhs.key.count
        }
        for (german, english) in templates {
            let pieces = german.components(separatedBy: "%@")
            var pattern = "(?s)^"
            for (index, piece) in pieces.enumerated() {
                if index > 0 { pattern += "(.*?)" }
                pattern += NSRegularExpression.escapedPattern(for: piece)
            }
            pattern += "$"
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
                  match.numberOfRanges == pieces.count else { continue }
            // Most placeholders contain user-provided names, addresses, or paths
            // and must remain verbatim. Only state/diagnostic templates need their
            // captures localized recursively (for example `an`/`aus` or a nested
            // validation error).
            let localizeCaptures = german.hasPrefix("Zustand geladen")
                || german.hasPrefix("DynDNS:")
                || german.hasPrefix("DynDNS-Update fehlgeschlagen:")
                || german.hasPrefix("Zugriff verweigert:")
                || german.hasPrefix("Ungültige API-Anfrage:")
                || german.hasPrefix("Zustand ungültig:")
                || german.hasPrefix("State-Konflikt:")
                || german.hasPrefix("Daemon-API nicht verfügbar:")
                || german.hasPrefix("API-Fehler:")
                || german.hasPrefix("Zustand ungültig – alle Features deaktiviert:")
                || german.hasPrefix("Zustandsdatei nicht lesbar:")
                || german.hasPrefix("Letzter Fehler:")
                || german.hasPrefix("wireguard-go konnte nicht gestartet werden:")
                || german.hasPrefix("Letzte Probe:")
                || german.hasPrefix("Portfreigabe UDP")
                || german.hasPrefix("nicht prüfbar:")
                || german.hasPrefix("nicht aktiv:")
                || german.hasPrefix("sshd -T fehlgeschlagen:")
                || german.hasPrefix("fehlgeschlagen:")
                || german.hasPrefix("Fehler:")
                || german.hasPrefix("Bildschirmfreigabe-ACL konnte nicht geprüft werden:")
                || german.hasPrefix("WireGuard-Tunnel gestoppt (")
                || german.hasPrefix("WireGuard-Tunnel konnte nicht gestartet werden:")
                || german.hasPrefix("WireGuard-Peers konnten nicht angewendet werden:")
            var values: [String] = []
            for index in 1..<match.numberOfRanges {
                let range = match.range(at: index)
                guard range.location != NSNotFound,
                      let swiftRange = Range(range, in: source) else { break }
                let rawValue = String(source[swiftRange])
                if localizeCaptures {
                    values.append(Self.translate(rawValue, language: .english))
                } else if german.hasPrefix("Peer-Endpoint:") {
                    values.append(localizeEndpointCapture(rawValue))
                } else if german.hasPrefix("Doppelter Peer:") {
                    values.append(localizeDuplicatePeerCapture(rawValue))
                } else if german == "%@ über %@" {
                    values.append(rawValue.replacingOccurrences(of: "Update-URL", with: "Update URL"))
                } else {
                    values.append(rawValue)
                }
            }
            guard values.count == pieces.count - 1 else { continue }
            var result = english
            var replacements: [(String, String)] = []
            for (index, value) in values.enumerated() {
                guard let placeholder = result.range(of: "%@") else { break }
                let marker = "__ROTHWIRE_CAPTURE_\(index)__"
                result.replaceSubrange(placeholder, with: marker)
                replacements.append((marker, value))
            }
            return TemplateTranslation(text: result, replacements: replacements)
        }
        return nil
    }

    private static func localizeDuplicatePeerCapture(_ source: String) -> String {
        // Validation uses prefixes such as `Adresse`, `ID`, `Name`, and
        // `Public Key`; only the first is language-specific.
        source.replacingOccurrences(of: "Adresse ", with: "Address ")
    }

    private static func localizeEndpointCapture(_ source: String) -> String {
        var result = source
        let labels = [
            "manuell": "manual",
            "öffentliche IP": "public IP",
            "lokale IP": "local IP",
            "WireGuard-IP": "WireGuard IP"
        ]
        for (german, english) in labels {
            result = result.replacingOccurrences(of: "(\(german))", with: "(\(english))")
        }
        return result
    }

    private static func applyDynamicPatterns(_ source: String) -> String {
        var result = source
        for (pattern, template) in dynamicPatterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            guard regex.firstMatch(in: result, range: range) != nil else { continue }
            result = regex.stringByReplacingMatches(
                in: result,
                options: [],
                range: range,
                withTemplate: template
            )
        }
        return result
    }

    // Exact app UI and static check strings. German remains the source language;
    // English translations use the same placeholders where values are inserted.
    private static let translations: [String: String] = [
        // App model and errors.
        "Zustand fehlerhaft – Details unten": "State error – details below",
        "Noch nicht eingerichtet": "Not set up yet",
        "Hintergrunddienst nicht erreichbar": "Background service is not reachable",
        "Status wird geladen …": "Loading status …",
        "%@ Fehler, %@ Warnungen": "%@ errors, %@ warnings",
        "%@ Warnungen": "%@ warnings",
        "Alles eingerichtet, mit Hinweisen": "Everything is set up, with notices",
        "Alles OK": "Everything is OK",
        "%@ – zuletzt geprüft vor %@ s": "%@ – last checked %@ s ago",
        "Daemon-API nicht verfügbar": "Daemon API is not available",
        "Kein Zustand geladen.": "No state loaded.",
        "Der vorhandene Zustand konnte nicht sicher gelesen werden": "The existing state could not be read safely",
        "Mindestens einen gültigen Benutzernamen angeben.": "Enter at least one valid user name.",
        "Ungültiger UDP-Port (1–65535).": "Invalid UDP port (1–65535).",
        "Ungültiger Endpoint: nur Hostname oder IP, ohne Port und Schema.": "Invalid endpoint: hostname or IP only, without port and scheme.",
        "Speichern fehlgeschlagen.": "Saving failed.",
        "Zuerst einrichten.": "Set up first.",
        "Unbekannter State-Fehler": "Unknown state error",
        "Speichern fehlgeschlagen: %@": "Saving failed: %@",
        "Hintergrunddienst nicht erreichbar. Bitte das Paket installieren bzw. rothwire-serverd starten. Erwartete Statusdatei: %@": "The background service is not reachable. Install the package or start rothwire-serverd. Expected status file: %@",

        // Navigation and common controls.
        "Einstellungen": "Settings",
        "Remote Login im LAN und über WireGuard, nur mit Schlüssel.": "Remote Login in the LAN and over WireGuard, key-only.",
        "Bildschirmfreigabe im LAN und über WireGuard.": "Screen sharing in the LAN and over WireGuard.",
        "Server-Tunnel, Client-Profile und fremde WireGuard-Dienste.": "Server tunnel, client profiles, and foreign WireGuard services.",
        "Clients anlegen, Status überwachen und Konfigurationen als .conf sichern.": "Create clients, monitor status, and save configurations as .conf files.",
        "Hostname automatisch auf die aktuelle öffentliche IP aktualisieren.": "Automatically update the hostname to the current public IP.",
        "Überwachung des OpenCode-Servers auf diesem Mac.": "Monitor the OpenCode server on this Mac.",
        "Systemchecks, Dateien und Versionen.": "System checks, files, and versions.",
        "Benutzer und WireGuard-Einstellungen.": "Users and WireGuard settings.",
        "Serverbetrieb": "Server operation",
        "Reiner Serverbetrieb": "Pure server mode",
        "Nur in diesem Modus werden Ruhezustand und FileVault (aus) geprüft.": "Only in this mode are Sleep and FileVault (off) checked.",
        "Dienst nicht erreichbar": "Service not reachable",
        "Jetzt prüfen & reparieren": "Check & repair now",
        "an": "on",
        "aus": "off",
        "Hinweis": "Notice",
        "Warnung": "Warning",
        "Fehler": "Error",
        "Sprache": "Language",
        "Alle Checks OK": "All checks OK",
        "Fenster öffnen": "Open window",
        "Rothwire Server beenden": "Quit Rothwire Server",
        "Zugriff verweigert": "Access denied",

        // Setup and state errors.
        "Remote-Zugang einrichten": "Set up remote access",
        "Schaltet SSH, Bildschirmfreigabe (VNC), den WireGuard-Tunnel und die OpenCode-Überwachung ein. Die App legt die Schlüssel an, schreibt die Konfiguration und der Hintergrunddienst prüft und repariert laufend. Einzelne Features lassen sich danach jederzeit wieder abschalten.": "Enables SSH, screen sharing (VNC), the WireGuard tunnel, and OpenCode monitoring. The app creates the keys and writes the configuration; the background service continuously checks and repairs them. Individual features can be turned off again afterwards.",
        "Einrichten": "Set up",
        "Zustand konnte nicht geladen werden": "State could not be loaded",
        "Erneut prüfen": "Check again",

        // Feature pages and checks.
        "Dieses Feature ist aus. Dienst und Port werden weiterhin geprüft und bei Bedarf deaktiviert.": "This feature is off. The service and port are still checked and disabled if necessary.",
        "Dieses Feature ist aus. Es wird nicht geprüft oder repariert.": "This feature is off. It is not checked or repaired.",
        "Aktiv": "Active",
        "OpenCode-Dienst": "OpenCode service",
        "Standard-URL": "Default URL",
        "Rothwire überwacht den OpenCode-Hintergrunddienst (launchd-Label %@) und ändert ihn nicht. Der Port ist der dokumentierte Standardport 49374 (macOS); die Konfigurationsdatei von OpenCode wird nicht gelesen.": "Rothwire monitors the OpenCode background service (launchd label %@) without changing it. The port is the documented default port 49374 (macOS); the OpenCode configuration file is not read.",
        "Noch keine Checks – sobald der Hintergrunddienst den Zustand gelesen hat, erscheinen sie hier.": "No checks yet – they will appear here after the background service has read the state.",
        "Noch keine Checks – sobald der Hintergrunddienst läuft, erscheinen sie hier.": "No checks yet – they will appear here once the background service is running.",
        "Checks": "Checks",
        "Tunnel": "Tunnel",
        "Tunnel-Netz": "Tunnel network",
        "UDP-Port": "UDP port",
        "Endpoint für Clients": "Endpoint for clients",
        "Öffentliche IP": "Public IP",
        "Server-Public-Key": "Server public key",
        "Status unbekannt": "Status unknown",
        "%@ Fehler": "%@ errors",
        "%@ Hinweise": "%@ notices",
        "Soll: %@": "Expected: %@",

        // Clients.
        "Client-Profile verwenden den DynDNS-Hostnamen %@.": "Client profiles use the DynDNS hostname %@.",
        "Client-Profile verwenden die öffentliche IP %@.": "Client profiles use the public IP %@.",
        "Öffentliche IP nicht erreichbar – Client-Profile verwenden die lokale IP %@. Im Router UDP %@ auf diese Adresse weiterleiten und erneut prüfen.": "The public IP is not reachable – client profiles use the local IP %@. Forward UDP %@ in the router to this address and check again.",
        "Weder öffentliche noch lokale IP ermittelbar – Client-Profile verwenden die WireGuard-IP %@.": "Neither a public nor a local IP could be determined – client profiles use the WireGuard IP %@.",
        "Noch keine Clients angelegt.": "No clients have been added yet.",
        "Neuer Client": "New client",
        "Name (z. B. iPhone)": "Name (e.g. iPhone)",
        "Hinzufügen": "Add",
        "Details anzeigen": "Show details",
        "Mit der offiziellen WireGuard-App per QR-Code importieren oder die .conf-Datei sichern.": "Import with the official WireGuard app using a QR code, or save the .conf file.",
        "Tunnel-Adresse": "Tunnel address",
        "Erstellt": "Created",
        "Kein Status verfügbar (Hintergrunddienst nicht erreichbar).": "No status available (the background service is not reachable).",
        "Konfiguration sichern…": "Save configuration…",
        "Entfernen": "Remove",
        "Schliessen": "Close",
        "QR-Code und Konfiguration enthalten den privaten Schlüssel des Clients – nicht weitergeben. Der Klartext der Konfiguration wird nicht angezeigt; „Konfiguration sichern…“ schreibt die .conf-Datei.": "The QR code and configuration contain the client's private key – do not share them. The plaintext configuration is not shown; “Save configuration…” writes the .conf file.",
        "Client „%@“ entfernen?": "Remove client “%@”?",
        "Abbrechen": "Cancel",
        "Der Zugang für dieses Gerät wird ungültig.": "Access for this device will become invalid.",
        "WireGuard-Konfiguration sichern": "Save WireGuard configuration",
        "Gesichert: %@": "Saved: %@",
        "Fehler: %@": "Error: %@",

        // DynDNS.
        "DynDNS aktiv": "DynDNS enabled",
        "Benutzername": "User name",
        "Passwort": "Password",
        "Übernehmen": "Apply",
        "Ohne Platzhalter wird die Update-URL nach DynDNS2-Protokoll mit den Parametern hostname und myip aufgerufen, Anmeldung per Basic-Auth. Alternativ {hostname} und {ip} in der URL verwenden. Ist DynDNS aktiv, verwenden Client-Profile den Hostnamen als Endpoint. Aktuell: %@.": "Without placeholders, the update URL is called using the DynDNS2 protocol with the hostname and myip parameters and Basic Auth. Alternatively, use {hostname} and {ip} in the URL. While DynDNS is enabled, client profiles use the hostname as the endpoint. Current: %@.",
        "DynDNS ist aus. Nach dem Aktivieren erscheinen hier die Checks.": "DynDNS is off. After enabling it, the checks will appear here.",
        "Gespeichert – der Dienst wendet die Änderungen an.": "Saved – the service is applying the changes.",

        // System and settings.
        "Dateien": "Files",
        "Zustand": "State",
        "Hintergrunddienst": "Background service",
        "Systemchecks": "System checks",
        "Zuerst „Einrichten“ wählen.": "Choose “Set up” first.",
        "Benutzer": "Users",
        "Benutzer mit Zugriff auf SSH und Bildschirmfreigabe (kommagetrennt).": "Users with access to SSH and screen sharing (comma-separated).",
        "z. B. alice, bob": "e.g. alice, bob",
        "Endpoint (manuell, optional)": "Endpoint (manual, optional)",
        "Automatisch: öffentliche IP, sonst lokale IP": "Automatic: public IP, otherwise local IP",
        "DNS für Clients (optional)": "DNS for clients (optional)",
        "Tunnel-Netz: %@ · Server-Public-Key: %@": "Tunnel network: %@ · Server public key: %@",
        "Leer lassen für automatische Ermittlung: Die öffentliche IP wird regelmässig ermittelt und von aussen geprüft (dafür muss der UDP-Port im Router manuell freigegeben sein). Ist sie erreichbar, verwenden Client-Profile die öffentliche IP, sonst die lokale IP. Ist DynDNS aktiv (eigene Seite), hat der DynDNS-Hostname Vorrang. Aktuell: %@. Änderungen an Port oder Endpoint gelten sofort; Client-Profile danach neu exportieren.": "Leave empty for automatic detection: the public IP is determined regularly and checked from outside (for this, the UDP port must be manually opened in the router). If it is reachable, client profiles use the public IP, otherwise the local IP. While DynDNS is enabled (on its own page), the DynDNS hostname takes precedence. Current: %@. Changes to the port or endpoint take effect immediately; export client profiles again afterwards.",
        "Letzte Ereignisse": "Recent events",

        // Endpoint source labels.
        "manuell": "manual",
        "öffentliche IP": "public IP",
        "lokale IP": "local IP",
        "WireGuard-IP": "WireGuard IP",

        // Check titles.
        "SSH-Drop-in": "SSH drop-in",
        "Effektive sshd-Konfiguration": "Effective sshd configuration",
        "SSH-Benutzer": "SSH users",
        "Bildschirmfreigabe": "Screen sharing",
        "VNC-Port": "VNC port",
        "VNC-Zugriff": "VNC access",
        "WireGuard-Werkzeuge": "WireGuard tools",
        "WireGuard-Werkzeuge fehlen: %@": "WireGuard tools are missing: %@",
        "Tunnel-Interface": "Tunnel interface",
        "Tunnel-Konfiguration": "Tunnel configuration",
        "Endpoint über öffentliche IP erreichbar": "Endpoint reachable via public IP",
        "Endpoint für Client-Profile": "Endpoint for client profiles",
        "DynDNS-Konfiguration": "DynDNS configuration",
        "DynDNS-Update": "DynDNS update",
        "Dienst": "Service",
        "Server-Prozess": "Server process",
        "Ruhezustand": "Sleep",
        "Neustart nach Stromausfall": "Restart after power failure",
        "Energieeinstellungen": "Power settings",
        "Automatische Updates": "Automatic updates",
        "Fremde WireGuard-Dienste": "Foreign WireGuard services",
        "Fremde WireGuard-Interfaces": "Foreign WireGuard interfaces",

        // Interpolated check templates. Captures are protected from phrase
        // replacement so user names and other values remain unchanged.
        "SSH-Zugang %@": "SSH access %@",
        "Post-Quantum-SSH-Schlüssel %@": "Post-quantum SSH key %@",
        "Client %@": "Client %@",
        "Benutzer %@ mit hinterlegtem Public Key": "User %@ with public key",
        "Key-only-Konfiguration für %@": "Key-only configuration for %@",
        "~/.ssh ist für Gruppe/Andere beschreibbar (%@)": "~/.ssh is writable by group/others (%@)",
        "authorized_keys ist für Gruppe/Andere beschreibbar (%@)": "authorized_keys is writable by group/others (%@)",
        "authorized_keys gehört nicht %@": "authorized_keys does not belong to %@",
        "fehlt: %@": "missing: %@",
        "zusätzlich: %@": "additional: %@",
        "aktualisiert auf %@, öffentliche IP ist jetzt %@": "updated to %@, public IP is now %@",
        "fehlgeschlagen: %@": "failed: %@",
        "%@ wireguard-go-Prozesse": "%@ wireguard-go processes",

        // Check desired values.
        "sshd_config.d wird eingebunden": "sshd_config.d is included",
        "Key-only-Konfiguration": "Key-only configuration",
        "Key-only-Anmeldung, AllowUsers %@": "Key-only login, AllowUsers %@",
        "aktiv, Port 22 lauscht": "active, port 22 listening",
        "deaktiviert, Port 22 geschlossen": "disabled, port 22 closed",
        "Mindestens ein Post-Quantum-Schlüssel": "At least one post-quantum key",
        "mindestens ein Benutzer": "at least one user",
        "Dienst aktiviert": "Service enabled",
        "deaktiviert": "disabled",
        "Port 5900 lauscht": "Port 5900 is listening",
        "Port 5900 geschlossen": "Port 5900 is closed",
        "Zugriff für %@": "Access for %@",
        "Display vorhanden": "Display present",
        "wireguard-go und wg vorhanden": "wireguard-go and wg are present",
        "Interface aktiv": "Interface active",
        "%@ mit %@ aktiv": "%@ with %@ active",
        "UDP %@ gebunden": "UDP %@ bound",
        "öffentliche IPv4 ermittelt": "public IPv4 determined",
        "UDP %@ über %@ erreichbar": "UDP %@ reachable via %@",
        "UDP %@ über die öffentliche IP erreichbar": "UDP %@ reachable via the public IP",
        "öffentliche IP, sonst lokale IP (oder manuell)": "public IP, otherwise local IP (or manual)",
        "Handshake aktuell": "Recent handshake",
        "Update-URL und Hostname gültig": "Update URL and hostname are valid",
        "Hostname zeigt auf die aktuelle öffentliche IP": "Hostname points to the current public IP",
        "Installierte und aktuelle Version vergleichen": "Compare installed and current versions",
        "sleep 0 (Rechner schläft nie)": "sleep 0 (the computer never sleeps)",
        "Sicherheits- und macOS-Updates automatisch": "Security and macOS updates automatically",
        "aus (für unbeaufsichtigten Neustart)": "off (for unattended restart)",
        "aktiv": "active",
        "kein fremder WireGuard-Manager": "no foreign WireGuard manager",
        "nur ein WireGuard-Manager": "only one WireGuard manager",

        // Check actual values and common diagnostic fragments.
        "Include vorhanden": "Include present",
        "Include fehlt": "Include missing",
        "sshd_config nicht lesbar": "sshd_config is not readable",
        "entspricht dem Sollzustand": "matches the desired state",
        "weicht vom Sollzustand ab": "differs from the desired state",
        "Datei nicht lesbar": "File is not readable",
        "Datei fehlt": "File is missing",
        "unbekannter Fehler": "unknown error",
        "nicht prüfbar ohne Root (sshd -T benötigt Zugriff auf die Hostkeys)": "cannot be checked without root (sshd -T requires access to host keys)",
        "sshd -T fehlgeschlagen: %@": "sshd -T failed: %@",
        "Dienst ist deaktiviert": "Service is disabled",
        "aktiviert, aber Port 22 lauscht nicht": "enabled, but port 22 is not listening",
        "Dienst ist aktiviert": "Service is enabled",
        "Port 22 lauscht": "Port 22 is listening",
        "Dienst ist aktiviert, Port 22 lauscht": "Service is enabled, port 22 is listening",
        "keine Benutzer konfiguriert": "no users configured",
        "Benutzerkonto existiert nicht": "User account does not exist",
        "authorized_keys ist leer": "authorized_keys is empty",
        "Keine Schlüssel zur Prüfung": "No keys to check",
        "%@ Schlüssel hinterlegt": "%@ keys installed",
        "nicht lesbar ohne Root": "not readable without root",
        "Kein ~/.ssh-Verzeichnis": "No ~/.ssh directory",
        "Keine authorized_keys": "No authorized_keys",
        "nicht prüfbar: %@": "cannot be checked: %@",
        "Dienst aktiviert (launchd)": "Service enabled (launchd)",
        "Port 5900 lauscht nicht": "Port 5900 is not listening",
        "keine Einschränkungsgruppe": "no restriction group",
        "ACL-Mitgliedschaft nicht lesbar": "ACL membership is not readable",
        "%@ Display(s) erkannt": "%@ display(s) detected",
        "kein Display erkannt": "no display detected",
        "nicht prüfbar": "cannot be checked",
        "vorhanden in %@": "present in %@",
        "fehlen: %@": "missing: %@",
        "%@ ohne Adresse %@": "%@ without address %@",
        "Tunnelstatus nicht verfügbar": "Tunnel status is not available",
        "Tunnel nicht aktiv": "Tunnel is not active",
        "Inhalt weicht vom Sollzustand ab": "Content differs from the desired state",
        "Rechte zu offen (%@)": "Permissions are too open (%@)",
        "gehört nicht root": "does not belong to root",
        "aktuell": "current",
        "%@ über %@": "%@ via %@",
        "%@ → %@ aktualisiert": "%@ → %@ updated",
        "%@ läuft (launchd)": "%@ is running (launchd)",
        "%@ läuft": "%@ is running",
        "TCP %@ lauscht (Standardport)": "TCP %@ is listening (default port)",
        "nicht lesbar als Text": "not readable as text",
        "nicht lesbar (Rechte auf %@ prüfen)": "not readable (check permissions on %@)",
        "nicht prüfbar ohne Root": "cannot be checked without root",
        "UDP-Port nicht gebunden": "UDP port is not bound",
        "erreichbar über %@:%@": "reachable via %@:%@",
        "nicht erreichbar über %@:%@": "not reachable via %@:%@",
        "noch nicht geprüft": "not checked yet",
        "noch nicht aktualisiert": "not updated yet",
        "nicht ermittelbar": "cannot be determined",
        "nicht prüfbar (öffentliche IP unbekannt)": "cannot be checked (public IP unknown)",
        "nicht ermittelbar (Fallback: %@)": "cannot be determined (fallback: %@)",
        "nicht in der laufenden Konfiguration": "not in the running configuration",
        "verbunden, Handshake vor %@, %@": "connected, handshake %@ ago, %@",
        "nicht verbunden, letzter Handshake vor %@, %@": "not connected, last handshake %@ ago, %@",
        "noch keine Verbindung": "no connection yet",
        "Update fehlgeschlagen (curl Exit %@)": "Update failed (curl exit %@)",
        "Anbieter meldet: %@": "Provider reports: %@",
        "aktualisiert": "updated",
        "Antwort des Versionsendpunkts ungültig.": "The version endpoint returned an invalid response.",
        "installiert %@, online %@": "installed %@, online %@",
        "läuft (launchd)": "running (launchd)",
        "geladen, aber nicht aktiv": "loaded, but not active",
        "nicht geladen": "not loaded",
        "läuft (PID %@)": "running (PID %@)",
        "kein Prozess gefunden": "no process found",
        "TCP %@ lauscht": "TCP %@ is listening",
        "TCP %@ lauscht nicht": "TCP %@ is not listening",
        "sleep %@ min": "%@ min sleep",
        "nicht aktiv: %@": "not enabled: %@",
        "nicht konfiguriert": "not configured",
        "pmset nicht lesbar": "pmset is not readable",
        "keine gefunden": "none found",
        "keine fremden Interfaces": "no foreign interfaces",
        "Feature ist aus": "Feature is off",

        // Check hints.
        "In /etc/ssh/sshd_config die Zeile „Include /etc/ssh/sshd_config.d/*“ ergänzen. Systemdateien werden nicht automatisch verändert.": "Add the line “Include /etc/ssh/sshd_config.d/*” to /etc/ssh/sshd_config. System files are not changed automatically.",
        "Drop-in wird neu geschrieben.": "The drop-in will be rewritten.",
        "Drop-in wird angelegt.": "The drop-in will be created.",
        "Wird vom Hintergrunddienst geprüft.": "Checked by the background service.",
        "Konfiguration mit „sshd -t“ prüfen.": "Check the configuration with “sshd -t”.",
        "Drop-in schreiben und sshd per SIGHUP neu laden.": "Write the drop-in and reload sshd with SIGHUP.",
        "Remote Login wird aktiviert.": "Remote Login will be enabled.",
        "Dienst wird gestartet.": "The service will be started.",
        "Remote Login wird deaktiviert.": "Remote Login will be disabled.",
        "In den Einstellungen Benutzer hinzufügen.": "Add users in Settings.",
        "Benutzer %@ ist auf diesem Mac nicht angelegt.": "User %@ has not been created on this Mac.",
        "Öffentlichen Schlüssel in %@ hinterlegen.": "Install the public key in %@.",
        "Unbekannte Algorithmusnamen prüfen oder durch unterstützte Hybrid-Schlüssel ersetzen.": "Check unknown algorithm names or replace them with supported hybrid keys.",
        "Verwende ssh-mldsa44-ed25519 oder ssh-mldsa87-p384 und entferne klassische Schlüssel.": "Use ssh-mldsa44-ed25519 or ssh-mldsa87-p384 and remove classical keys.",
        "Benutzerkonto oder Home-Verzeichnis nicht lesbar": "User account or home directory is not readable",
        "Bildschirmfreigabe wird aktiviert (ggf. in den Systemeinstellungen bestätigen).": "Screen sharing will be enabled (confirm in System Settings if necessary).",
        "Bildschirmfreigabe wird deaktiviert.": "Screen sharing will be disabled.",
        "Bildschirmfreigabe starten.": "Start screen sharing.",
        "ACL-Prüfung wiederholen.": "Repeat the ACL check.",
        "ACL-Gruppe wird erstellt.": "The ACL group will be created.",
        "ACL-Mitgliedschaft wird an den Sollzustand angeglichen.": "ACL membership will be aligned with the desired state.",
        "Bei Headless-Betrieb kann die Bildschirmfreigabe schwarz bleiben; ggf. Dummy-Display verwenden.": "With headless operation, screen sharing can remain black; use a dummy display if necessary.",
        "Paket neu installieren.": "Reinstall the package.",
        "Tunnel wird neu aufgebaut.": "The tunnel will be rebuilt.",
        "Wird vom Hintergrunddienst geprüft (oder mit Root ausführen).": "Checked by the background service (or run with root).",
        "Letzter Fehler: %@": "Last error: %@",
        "Tunnel wird gestartet.": "The tunnel will be started.",
        "Konfiguration wird neu geschrieben.": "The configuration will be rewritten.",
        "Konfiguration wird geschrieben.": "The configuration will be written.",
        "Portfreigabe UDP %@ im Router auf %@ einrichten (manuell).": "Set up UDP %@ port forwarding in the router to %@ (manually).",
        "Bis dahin verwenden Client-Profile die lokale IP %@.": "Until then, client profiles use the local IP %@.",
        "Ohne Freigabe ist der Endpoint von aussen nicht erreichbar.": "Without port forwarding, the endpoint is not reachable from outside.",
        "Letzte Probe: %@.": "Last probe: %@.",
        "Ermittlung über api.ipify.org, ifconfig.me und icanhazip.com; Internetverbindung prüfen.": "Detection via api.ipify.org, ifconfig.me, and icanhazip.com; check the internet connection.",
        "Wird geprüft, sobald die öffentliche IP ermittelbar ist.": "Will be checked as soon as the public IP can be determined.",
        "Öffentliche IP nicht erreichbar – Client-Profile verwenden die lokale IP.": "The public IP is not reachable – client profiles use the local IP.",
        "Konfiguration anwenden (Client neu speichern oder Dienst neu starten).": "Apply the configuration (save the client again or restart the service).",
        "Portfreigabe UDP %@ im Router und Endpoint prüfen.": "Check UDP %@ port forwarding in the router and the endpoint.",
        "Update-URL, Hostname sowie Benutzername und Passwort prüfen.": "Check the update URL, hostname, user name, and password.",
        "Wird beim nächsten Durchlauf aktualisiert.": "Will be updated on the next run.",
        "Update-URL, Benutzername/Passwort und Hostname prüfen.": "Check the update URL, user name/password, and hostname.",
        "Wird nach der nächsten Ermittlung der öffentlichen IP aktualisiert.": "Will be updated after the next public IP detection.",
        "Als Benutzer (UID %@) `opencode service start` ausführen; OpenCode legt den LaunchAgent an.": "Run `opencode service start` as user (UID %@); OpenCode creates the LaunchAgent.",
        "Im Terminal `opencode service restart` ausführen.": "Run `opencode service restart` in Terminal.",
        "Im Terminal `opencode service start` ausführen.": "Run `opencode service start` in Terminal.",
        "Standardport des OpenCode-Dienstes laut Doku (macOS). Mit `opencode service status` prüfen; ein abweichend konfigurierter Port wird nicht geprüft.": "The OpenCode service's default port according to the documentation (macOS). Check with `opencode service status`; a differently configured port is not checked.",
        "OpenCode auf Version %@ aktualisieren.": "Update OpenCode to version %@.",
        "Mit `opencode --version` und der Internetverbindung prüfen.": "Check with `opencode --version` and the internet connection.",
        "Rechner würde einfrieren und Remote-Zugang verlieren.": "The computer would freeze and remote access would be lost.",
        "Nach Stromausfall startet der Mac nicht von selbst.": "The Mac will not restart automatically after a power failure.",
        "Wird beim Einrichten eingeschaltet; sshd und Bildschirmfreigabe werden zugelassen.": "Will be enabled during setup; sshd and screen sharing will be allowed.",
        "Nach einem Neustart ist eine lokale Anmeldung zum Entsperren nötig; Remote-Zugang startet erst danach.": "After a restart, a local login is required to unlock; remote access starts only afterwards.",
        "Systemeinstellungen → Allgemein → Softwareupdate.": "System Settings → General → Software Update.",
        "Fremde WireGuard-Dienste können dasselbe Tunnelnetz verwalten. Sie werden nicht automatisch entfernt.": "Foreign WireGuard services can manage the same tunnel network. They are not removed automatically.",
        "Nur ein Prozess darf das Tunnelnetz verwalten. Fremde Interfaces werden nicht automatisch beendet.": "Only one process may manage the tunnel network. Foreign interfaces are not stopped automatically.",

        // Validation and API errors shown by the app.
        "Name darf nicht leer sein": "Name must not be empty",
        "Peer „%@“ existiert bereits": "Peer “%@” already exists",
        "Name enthält ungültige Zeichen": "Name contains invalid characters",
        "Server-Schlüssel fehlt": "Server key is missing",
        "Keine freie Adresse im Tunnelnetz mehr": "No free address left in the tunnel network",
        "Ungültige Tunneladresse: %@": "Invalid tunnel address: %@",
        "Mindestens einen Benutzer für SSH oder VNC angeben": "Enter at least one user for SSH or VNC",
        "Ungültiger Benutzername: %@": "Invalid user name: %@",
        "Ungültiger WireGuard-Schlüssel": "Invalid WireGuard key",
        "Ungültiger Port: %@": "Invalid port: %@",
        "Ungültiger Endpoint: %@": "Invalid endpoint: %@",
        "Ungültiger Peer-Name: %@": "Invalid peer name: %@",
        "Ungültiger DNS-Wert: %@": "Invalid DNS value: %@",
        "Doppelter Peer: %@": "Duplicate peer: %@",
        "Public/Private-Key-Paar passt nicht: %@": "Public/private key pair does not match: %@",
        "Update-URL fehlt": "Update URL is missing",
        "Ungültige Update-URL (http oder https erwartet)": "Invalid update URL (http or https expected)",
        "Hostname fehlt": "Hostname is missing",
        "Ungültiger Hostname": "Invalid hostname",
        "Benutzername oder Passwort zu lang": "User name or password is too long",
        "Zugriff verweigert: %@": "Access denied: %@",
        "Administratorrechte in der admin-Gruppe erforderlich": "administrator membership in the admin group is required",
        "Ungültige API-Anfrage: %@": "Invalid API request: %@",
        "Zustand ungültig: %@": "State is invalid: %@",
        "State-Konflikt: %@": "State conflict: %@",
        "Daemon-API nicht verfügbar: %@": "Daemon API is not available: %@",
        "API-Fehler: %@": "API error: %@",
        "API-Anfrage konnte nicht verarbeitet werden": "API request could not be processed",
        "Peer-Credentials konnten nicht gelesen werden": "Peer credentials could not be read",
        "Unbekannte Peer-Credential-Version": "Unknown peer credential version",
        "Socket-Timeout": "Socket timeout",
        "Temporäre Datei konnte nicht sicher erstellt werden: %@": "The temporary file could not be created safely: %@",

        // Daemon events and status details displayed by the app.
        "Zustand über API aktualisiert": "State updated through the API",
        "Zustandsdatei entfernt – alle Features deaktiviert": "State file removed – all features disabled",
        "Zustandsdatei nicht lesbar: %@": "State file is not readable: %@",
        "Der Zustand existiert bereits": "The state already exists",
        "Der Zustand wurde zwischenzeitlich geändert": "The state was changed in the meantime",
        "Der Dienst wird beendet": "The service is shutting down",
        "State fehlt": "State is missing",
        "Unbekannte Protokollversion": "Unknown protocol version",
        "Peer-Endpoint: %@": "Peer endpoint: %@",
        "DynDNS aktualisiert: %@ → %@": "DynDNS updated: %@ → %@",
        "DynDNS-Update fehlgeschlagen: %@": "DynDNS update failed: %@",
        "öffentliche IP nicht ermittelbar": "public IP cannot be determined",
        "lokale IP nicht ermittelbar": "local IP cannot be determined",
        "Dienst beendet": "Service stopped",

        // Reconciler events and additional daemon diagnostics.
        "DynDNS: %@": "DynDNS: %@",
        "Zustand geladen (SSH %@, VNC %@, WireGuard %@)": "State loaded (SSH %@, VNC %@, WireGuard %@)",
        "Zustand ungültig – alle Features deaktiviert: %@": "State invalid – all features disabled: %@",
        "Unbekannter API-Fehler": "Unknown API error",
        "Anfrage ist zu groß": "Request is too large",
        "Ungültige Frame-Länge": "Invalid frame length",
        "(ungültiger Server-Schlüssel)": "(invalid server key)",
        "Installierte Version nicht ermittelbar.": "Installed version cannot be determined.",
        "Aktuelle Version nicht abrufbar.": "Current version cannot be retrieved.",
        "SSH-Drop-in geschrieben": "SSH drop-in written",
        "sshd neu geladen": "sshd reloaded",
        "SSH-Drop-in entfernt": "SSH drop-in removed",
        "SSH-Drop-in konnte nicht entfernt werden: %@": "SSH drop-in could not be removed: %@",
        "Remote Login aktiviert": "Remote Login enabled",
        "Remote Login aktiviert (systemsetup)": "Remote Login enabled (systemsetup)",
        "Remote Login deaktiviert": "Remote Login disabled",
        "Remote Login ließ sich nicht deaktivieren. Ggf. in den Systemeinstellungen ausschalten.": "Remote Login could not be disabled. Turn it off in System Settings if necessary.",
        "Remote Login konnte nicht aktiviert werden. Ggf. dem Hintergrunddienst unter Datenschutz → Festplattenvollzugriff erlauben oder in den Systemeinstellungen einschalten.%@": "Remote Login could not be enabled. Allow the background service under Privacy & Security → Full Disk Access or enable it in System Settings.%@",
        "Bildschirmfreigabe aktiviert": "Screen sharing enabled",
        "Bildschirmfreigabe deaktiviert": "Screen sharing disabled",
        "Bildschirmfreigabe konnte nicht gestartet werden. Ggf. in den Systemeinstellungen → Allgemein → Freigaben einschalten.": "Screen sharing could not be started. Enable it in System Settings → General → Sharing if necessary.",
        "Bildschirmfreigabe ließ sich nicht deaktivieren. Ggf. in den Systemeinstellungen ausschalten.": "Screen sharing could not be disabled. Turn it off in System Settings if necessary.",
        "Bildschirmfreigabe-ACL konnte nicht geprüft werden: %@": "Screen sharing ACL could not be checked: %@",
        "Bildschirmfreigabe-ACL-Gruppe erstellt": "Screen sharing ACL group created",
        "Bildschirmfreigabe-ACL-Gruppe konnte nicht erstellt werden: %@": "Screen sharing ACL group could not be created: %@",
        "Bildschirmfreigabe-ACL-Mitglieder konnten nicht gelesen werden": "Screen sharing ACL members could not be read",
        "Bildschirmfreigabe-Zugriff für %@ ergänzt": "Screen sharing access for %@ added",
        "Bildschirmfreigabe-Zugriff für %@ konnte nicht ergänzt werden: %@": "Screen sharing access for %@ could not be added: %@",
        "Bildschirmfreigabe-Zugriff für %@ entfernt": "Screen sharing access for %@ removed",
        "Bildschirmfreigabe-Zugriff für %@ konnte nicht entfernt werden: %@": "Screen sharing access for %@ could not be removed: %@",
        "Energieeinstellungen angepasst: %@": "Power settings adjusted: %@",
        "pmset fehlgeschlagen: %@": "pmset failed: %@",
        "Energieeinstellungen nicht lesbar (pmset -g custom)": "Power settings are not readable (pmset -g custom)",
        "Firewall eingeschaltet": "Firewall enabled",
        "Firewall konnte nicht eingeschaltet werden: %@": "Firewall could not be enabled: %@",
        "ungültige Probe-Parameter": "Invalid probe parameters",
        "UDP-Probe von außen empfangen: %@": "UDP probe received from outside: %@",
        "Probe abgelaufen": "Probe timed out",
        "keine UDP-Probe auf Port %@ empfangen": "No UDP probe received on port %@",
        "wireguard-go konnte nicht gestartet werden: %@": "wireguard-go could not be started: %@",
        "wireguard-go beendete sich (Status %@)": "wireguard-go exited (status %@)",
        "wireguard-go beendete sich (Status %@); Neustart wird versucht.": "wireguard-go exited (status %@); restarting.",
        "Tunnel-Konfiguration geschrieben": "Tunnel configuration written",
        "Tunnel-Konfiguration entfernt": "Tunnel configuration removed",
        "WireGuard-Tunnel gestartet (%@)": "WireGuard tunnel started (%@)",
        "WireGuard-Tunnel gestoppt (%@)": "WireGuard tunnel stopped (%@)",
        "WireGuard-Tunnel konnte nicht gestartet werden: %@": "WireGuard tunnel could not be started: %@",
        "WireGuard-Peers/Konfiguration angewendet": "WireGuard peers/configuration applied",
        "WireGuard-Peers konnten nicht angewendet werden: %@": "WireGuard peers could not be applied: %@",
        "wireguard-go meldete kein Interface": "wireguard-go reported no interface",
        "wireguard-go beendete sich vor dem UAPI-Socket": "wireguard-go exited before the UAPI socket",
        "wireguard-go erstellte keinen UAPI-Socket": "wireguard-go created no UAPI socket",
        "ungültige Tunneladresse: %@": "invalid tunnel address: %@",
        "ifconfig fehlgeschlagen: %@": "ifconfig failed: %@",
        "route add fehlgeschlagen: %@": "route add failed: %@",
        "wg setconf fehlgeschlagen: %@": "wg setconf failed: %@",
        "wireguard-go meldete ungültiges Interface: %@": "wireguard-go reported an invalid interface: %@",
        "wireguard-go beendete sich vorzeitig (Status %@)": "wireguard-go exited early (status %@)",
        "Socket konnte nicht erstellt werden": "The socket could not be created",
        "Socket konnte nicht lauschen": "The socket could not listen",
        "Socket-Rechte konnten nicht gesetzt werden": "Socket permissions could not be set",
        "APIantwort ohne State": "API response did not contain state",
        "APIantwort ohne aktualisierten State": "API response did not contain updated state",
        "Socket-Pfad ist zu lang": "Socket path is too long",
        "Socket konnte nicht gebunden werden: %@": "The socket could not be bound: %@",
        "Verbindung geschlossen": "Connection closed",
        "Lesen fehlgeschlagen": "Reading failed",
        "Schreiben fehlgeschlagen": "Writing failed"
    ]

    // Phrases are intentionally applied after exact translations. They cover
    // interpolated check values without requiring a second status schema.
    private static let phraseTranslations: [String: String] = [
        "Key-only-Konfiguration für": "Key-only configuration for",
        "Benutzer %@ mit hinterlegtem Public Key": "User %@ with public key",
        "Benutzer ": "User ",
        "mit hinterlegtem Public Key": "with public key",
        "SSH-Zugang": "SSH access",
        "Client ": "Client ",
        "Zugriff für": "Access for",
        "fehlt:": "missing:",
        "zusätzlich:": "additional:",
        "Inhalt weicht vom Sollzustand ab": "Content differs from the desired state",
        "weicht vom Sollzustand ab": "differs from the desired state",
        "Sollzustand": "desired state",
        "ist für Gruppe/Andere beschreibbar": "is writable by group/others",
        "gehört nicht": "does not belong to",
        "Schlüssel hinterlegt": "keys installed",
        "nicht prüfbar": "cannot be checked",
        "nicht lesbar": "not readable",
        "nicht aktiv": "not active",
        "nicht erreichbar": "not reachable",
        "nicht ermittelbar": "cannot be determined",
        "nicht verfügbar": "not available",
        "nicht geladen": "not loaded",
        "nicht konfiguriert": "not configured",
        "fehlgeschlagen": "failed",
        "aktualisiert auf": "updated to",
        "öffentliche IP ist jetzt": "public IP is now",
        "aktualisiert": "updated",
        "läuft": "is running",
        "geladen, aber nicht aktiv": "loaded, but not active",
        "kein Prozess gefunden": "no process found",
        "lauscht nicht": "is not listening",
        "lauscht": "is listening",
        "gebunden": "bound",
        "veraltet": "outdated",
        "Dienst ist deaktiviert": "Service is disabled",
        "Dienst ist aktiviert": "Service is enabled",
        "Dienst aktiviert": "Service enabled",
        "Dienst deaktiviert": "Service disabled",
        "Portfreigabe": "Port forwarding",
        "im Router": "in the router",
        "einrichten": "set up",
        "Prüfen": "Check",
        "prüfen": "check",
        "Öffentliche IP": "Public IP",
        "öffentliche IP": "public IP",
        "lokale IP": "local IP",
        "manuell": "manual",
        "die lokale IP": "the local IP",
        "nicht gesetzt": "not set",
        "wireguard-go-Prozesse": "wireguard-go processes",
        "macOS-Updates": "macOS updates",
        "Sicherheitsupdates": "security updates",
        "WireGuard-IP": "WireGuard IP",
        "Client-Profile": "client profiles",
        "Benutzername": "User name",
        "Passwort": "Password",
        "Hostname": "Hostname",
        "Update-URL": "Update URL",
        "Benutzer": "User",
        "Benutzerkonto": "User account",
        "existiert nicht": "does not exist",
        "ist leer": "is empty",
        "Datei": "File",
        "fehlt": "is missing",
        "vorhanden": "present",
        "fehlen": "are missing",
        "Interface": "Interface",
        "Tunnelstatus": "Tunnel status",
        "Tunnel": "Tunnel",
        "Konfiguration": "Configuration",
        "Konfigurationen": "Configurations",
        "Rechte": "Permissions",
        "zu offen": "too open",
        " root": " root",
        "Display": "Display",
        "erkannt": "detected",
        "kein Display": "no display",
        "ACL": "ACL",
        "Mitgliedschaft": "membership",
        "Einschränkungsgruppe": "restriction group",
        "Bildschirmfreigabe": "Screen sharing",
        "Remote Login": "Remote Login",
        "Hintergrunddienst": "background service",
        "Wird": "Will be",
        "wird": "will be",
        "geprüft": "checked",
        "neu geschrieben": "rewritten",
        "neu aufgebaut": "rebuilt",
        "gestartet": "started",
        "angelegt": "created",
        "aktiviert": "enabled",
        "deaktiviert": "disabled",
        "letzte": "last",
        "Letzter": "Last",
        "Fehler": "error",
        "Warnungen": "warnings",
        "Hinweise": "notices",
        "zuletzt geprüft": "last checked",
        "noch keine": "no",
        "noch nicht": "not yet",
        "verbunden": "connected",
        "Handshake": "handshake",
        "letzter Handshake": "last handshake",
        "Konfiguration anwenden": "Apply configuration",
        "neu speichern": "save again",
        "Dienst neu starten": "restart service",
        "Provider": "Provider",
        "Anbieter meldet": "Provider reports",
        "curl Exit": "curl exit",
        "Version": "Version",
        "installiert": "installed",
        "online": "online",
        "Standardport": "default port",
        "laut Doku": "according to the documentation",
        "Internetverbindung": "internet connection",
        "ermittelt": "determined",
        "ermittlung": "detection",
        "von aussen": "from outside",
        "Regelmässig": "regularly",
        "regelmässig": "regularly",
        "Änderungen": "Changes",
        "gelten": "take effect",
        "sofort": "immediately",
        " eksportieren": " export",
        "Ereignisse": "events",
        "Letzte": "Recent",
        "Dateien": "Files",
        "Systemchecks": "System checks",
        "Einstellungen": "Settings",
        "Zustand": "State",
        "State": "State",
        "API": "API",
        "Unbekannte": "Unknown",
        "Unbekannter": "Unknown",
        "Protokollversion": "protocol version",
        "beendet": "stopped",
        "über API": "through the API",
        "entfernt": "removed",
        "geladen": "loaded",
        " ungültig": " invalid",
        "alle Features": "all features"
    ]

    // Full-string patterns for values that cannot be translated by a simple
    // phrase replacement without damaging user-provided data.
    private static let dynamicPatterns: [(String, String)] = [
        (#"^SSH-Zugang (.+)$"#, "SSH access $1"),
        (#"^Benutzer (.+) mit hinterlegtem Public Key$"#, "User $1 with public key"),
        (#"^Key-only-Konfiguration für (.+)$"#, "Key-only configuration for $1"),
        (#"^Key-only-Anmeldung, AllowUsers (.+)$"#, "Key-only login, AllowUsers $1"),
        (#"^Zugriff für (.+)$"#, "Access for $1"),
        (#"^fehlt: (.+)$"#, "missing: $1"),
        (#"^zusätzlich: (.+)$"#, "additional: $1"),
        (#"^%@ Schlüssel hinterlegt$"#, "%@ keys installed"),
        (#"^(\d+) Schlüssel hinterlegt$"#, "$1 keys installed"),
        (#"^Post-Quantum-SSH-Schlüssel (.+)$"#, "Post-quantum SSH key $1"),
        (#"^(\d+) Schlüssel mit unbekanntem Algorithmus$"#, "$1 keys with an unknown algorithm"),
        (#"^(\d+) klassische Schlüssel, (\d+) Post-Quantum-Schlüssel$"#, "$1 classical keys, $2 post-quantum keys"),
        (#"^(\d+) Post-Quantum-Hybrid-Schlüssel$"#, "$1 post-quantum hybrid keys"),
        (#"^Benutzer (.+) ist auf diesem Mac nicht angelegt\.$"#, "User $1 has not been created on this Mac."),
        (#"^Öffentlichen Schlüssel in (.+) hinterlegen\.$"#, "Install the public key in $1."),
        (#"^~/.ssh ist für Gruppe/Andere beschreibbar \((.+)\)$"#, "~/.ssh is writable by group/others ($1)"),
        (#"^authorized_keys ist für Gruppe/Andere beschreibbar \((.+)\)$"#, "authorized_keys is writable by group/others ($1)"),
        (#"^authorized_keys gehört nicht (.+)$"#, "authorized_keys does not belong to $1"),
        (#"^nicht prüfbar: (.+)$"#, "cannot be checked: $1"),
        (#"^sshd -T fehlgeschlagen: (.+)$"#, "sshd -T failed: $1"),
        (#"^vorhanden in (.+)$"#, "present in $1"),
        (#"^fehlen: (.+)$"#, "missing: $1"),
        (#"^(\S+) ohne Adresse (\S+)$"#, "$1 without address $2"),
        (#"^(\S+), (\S+), UDP (\d+)$"#, "$1, $2, UDP $3"),
        (#"^Inhalt weicht vom Sollzustand ab$"#, "Content differs from the desired state"),
        (#"^Rechte zu offen \((.+)\)$"#, "Permissions are too open ($1)"),
        (#"^nicht lesbar \(Rechte auf (.+) prüfen\)$"#, "not readable (check permissions on $1)"),
        (#"^UDP (\d+) gebunden$"#, "UDP $1 bound"),
        (#"^UDP (\d+) über (.+) erreichbar$"#, "UDP $1 reachable via $2"),
        (#"^erreichbar über (.+):(\d+)$"#, "reachable via $1:$2"),
        (#"^nicht erreichbar über (.+):(\d+)$"#, "not reachable via $1:$2"),
        (#"^nicht ermittelbar \(Fallback: (.+)\)$"#, "cannot be determined (fallback: $1)"),
        (#"^verbunden, Handshake vor (.+), (.+)$"#, "connected, handshake $1 ago, $2"),
        (#"^nicht verbunden, letzter Handshake vor (.+), (.+)$"#, "not connected, last handshake $1 ago, $2"),
        (#"^aktualisiert auf (.+), öffentliche IP ist jetzt (.+)$"#, "updated to $1, public IP is now $2"),
        (#"^(.+) → (.+) aktualisiert$"#, "$1 → $2 updated"),
        (#"^fehlgeschlagen: (.+)$"#, "failed: $1"),
        (#"^installiert (.+), online (.+)$"#, "installed $1, online $2"),
        (#"^läuft \(PID (\d+)\)$"#, "running (PID $1)"),
        (#"^TCP (\d+) lauscht$"#, "TCP $1 is listening"),
        (#"^TCP (\d+) lauscht nicht$"#, "TCP $1 is not listening"),
        (#"^sleep (\d+) min$"#, "$1 min sleep"),
        (#"^nicht aktiv: (.+)$"#, "not enabled: $1"),
        (#"^Sockets: (.+)$"#, "Sockets: $1"),
        (#"^(\d+) wireguard-go-Prozesse$"#, "$1 wireguard-go processes"),
        (#"^Peer „(.+)“ existiert bereits$"#, "Peer “$1” already exists"),
        (#"^Ungültige Tunneladresse: (.+)$"#, "Invalid tunnel address: $1"),
        (#"^Ungültiger Benutzername: (.+)$"#, "Invalid user name: $1"),
        (#"^Ungültiger Port: (.+)$"#, "Invalid port: $1"),
        (#"^Ungültiger Endpoint: (.+)$"#, "Invalid endpoint: $1"),
        (#"^Ungültiger Peer-Name: (.+)$"#, "Invalid peer name: $1"),
        (#"^Ungültiger DNS-Wert: (.+)$"#, "Invalid DNS value: $1"),
        (#"^Doppelter Peer: (.+)$"#, "Duplicate peer: $1"),
        (#"^Public/Private-Key-Paar passt nicht: (.+)$"#, "Public/private key pair does not match: $1"),
        (#"^DynDNS: (.+)$"#, "DynDNS: $1"),
        (#"^DynDNS aktualisiert: (.+) → (.+)$"#, "DynDNS updated: $1 → $2"),
        (#"^DynDNS-Update fehlgeschlagen: (.+)$"#, "DynDNS update failed: $1"),
        (#"^Zustandsdatei nicht lesbar: (.+)$"#, "State file is not readable: $1"),
        (#"^Zustand über API aktualisiert$"#, "State updated through the API"),
        (#"^Zustand geladen \(SSH (an|aus), VNC (an|aus), WireGuard (an|aus)\)$"#, "State loaded (SSH $1, VNC $2, WireGuard $3)"),
        (#"^Zustand ungültig – alle Features deaktiviert: (.+)$"#, "State invalid – all features disabled: $1"),
        (#"^Peer-Endpoint: (.+)$"#, "Peer endpoint: $1"),
        (#"^Version (.+), PID (\d+)$"#, "Version $1, PID $2"),
        (#"Portfreigabe UDP (\d+) im Router auf (.+?) einrichten \(manuell\)\."#, "Set up UDP $1 port forwarding in the router to $2 (manually)."),
        (#"Bis dahin verwenden Client-Profile die lokale IP ([^\s]+)\."#, "Until then, client profiles use the local IP $1."),
        (#"Ohne Freigabe ist der Endpoint von aussen nicht erreichbar\."#, "Without port forwarding, the endpoint is not reachable from outside."),
        (#"keine UDP-Probe auf Port (\d+) empfangen"#, "no UDP probe received on port $1"),
        (#"UDP-Probe von außen empfangen: (.+)"#, "UDP probe received from outside: $1"),
        (#"Probe abgelaufen"#, "Probe timed out"),
        (#"ungültige Probe-Parameter"#, "Invalid probe parameters"),
        (#"Letzte Probe: (.+)$"#, "Last probe: $1")
    ]
}

extension CheckResult {
    /// A localized copy for app UI; the original check remains unchanged for
    /// CLI output and the daemon's JSON status snapshot.
    public func localized(for language: AppLanguage) -> CheckResult {
        AppLocalizer(language: language).check(self)
    }
}

extension EndpointSource {
    public func localizedLabel(for language: AppLanguage) -> String {
        AppLocalizer(language: language).text(label)
    }
}
