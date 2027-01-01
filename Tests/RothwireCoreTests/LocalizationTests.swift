import XCTest
@testable import RothwireCore

final class LocalizationTests: XCTestCase {
    func testGermanLocalizationKeepsSourceStrings() {
        let localizer = AppLocalizer(language: .german)
        XCTAssertEqual(localizer.text("Einstellungen"), "Einstellungen")
        XCTAssertEqual(localizer.text("%@ Warnungen", "2"), "2 Warnungen")
    }

    func testEnglishTemplatesAndNavigation() {
        let localizer = AppLocalizer(language: .english)
        XCTAssertEqual(localizer.text("Einstellungen"), "Settings")
        XCTAssertEqual(localizer.text("Jetzt prüfen & reparieren"), "Check & repair now")
        XCTAssertEqual(localizer.text("%@ Fehler, %@ Warnungen", "2", "1"), "2 errors, 1 warnings")
        XCTAssertEqual(localizer.text("Client „%@“ entfernen?", "iPhone"), "Remove client “iPhone”?")
    }

    func testCheckLocalizationDoesNotMutateDaemonValue() {
        let check = CheckResult(
            id: "ssh.user.alice",
            category: "SSH",
            title: "SSH-Zugang alice",
            feature: .ssh,
            state: .error,
            desired: "Benutzer alice mit hinterlegtem Public Key",
            actual: "Benutzerkonto existiert nicht",
            hint: "Benutzer alice ist auf diesem Mac nicht angelegt."
        )
        let english = check.localized(for: .english)
        XCTAssertEqual(english.title, "SSH access alice")
        XCTAssertEqual(english.desired, "User alice with public key")
        XCTAssertEqual(english.actual, "User account does not exist")
        XCTAssertEqual(english.hint, "User alice has not been created on this Mac.")
        XCTAssertEqual(check.title, "SSH-Zugang alice")
        XCTAssertEqual(check.actual, "Benutzerkonto existiert nicht")
    }

    func testInterpolatedCheckValuesAreLocalized() {
        let localizer = AppLocalizer(language: .english)
        XCTAssertEqual(localizer.text("2 Display(s) erkannt"), "2 display(s) detected")
        XCTAssertEqual(
            localizer.text("verbunden, Handshake vor 2 min, ↓ 4 KB ↑ 8 KB"),
            "connected, handshake 2 min ago, ↓ 4 KB ↑ 8 KB"
        )
        XCTAssertEqual(localizer.text("192.168.1.2:51820 (lokale IP)"), "192.168.1.2:51820 (local IP)")
        XCTAssertEqual(localizer.text("Zugriff verweigert: State fehlt"), "Access denied: State is missing")
        XCTAssertEqual(localizer.text("Zugriff verweigert"), "Access denied")
        XCTAssertEqual(
            localizer.text("Zugriff verweigert: Administratorrechte in der admin-Gruppe erforderlich"),
            "Access denied: administrator membership in the admin group is required"
        )
        XCTAssertEqual(
            localizer.text("Zustand geladen (SSH an, VNC aus, WireGuard an)"),
            "State loaded (SSH on, VNC off, WireGuard on)"
        )
        XCTAssertEqual(localizer.text("Peer „Benutzer“ existiert bereits"), "Peer “Benutzer” already exists")
        XCTAssertEqual(localizer.text("SSH-Zugang Benutzer"), "SSH access Benutzer")
        XCTAssertEqual(localizer.text("Zugriff für Benutzer"), "Access for Benutzer")
        XCTAssertEqual(localizer.text("Doppelter Peer: Adresse 10.77.0.2"), "Duplicate peer: Address 10.77.0.2")
        XCTAssertEqual(localizer.text("Doppelter Peer: Benutzer"), "Duplicate peer: Benutzer")
        XCTAssertEqual(localizer.text("nicht prüfbar: unbekannter Fehler"), "cannot be checked: unknown error")
        XCTAssertEqual(localizer.text("fehlgeschlagen: unbekannter Fehler"), "failed: unknown error")
        XCTAssertEqual(
            localizer.text("nicht aktiv: macOS-Updates, Sicherheitsupdates"),
            "not enabled: macOS updates, security updates"
        )
        XCTAssertEqual(localizer.text("Client Benutzer"), "Client Benutzer")
        XCTAssertEqual(
            localizer.text("Portfreigabe UDP 51820 im Router auf die lokale IP einrichten (manuell)."),
            "Set up UDP 51820 port forwarding in the router to the local IP (manually)."
        )
        XCTAssertEqual(localizer.text("AllowUsers (nicht gesetzt)"), "AllowUsers (not set)")
        XCTAssertEqual(localizer.text("APIantwort ohne State"), "API response did not contain state")
        XCTAssertEqual(localizer.text("Socket konnte nicht erstellt werden"), "The socket could not be created")
        XCTAssertEqual(
            localizer.text("Sockets: utun5; 2 wireguard-go-Prozesse"),
            "Sockets: utun5; 2 wireguard-go processes"
        )
        XCTAssertEqual(localizer.text("vpn.example.com über Update-URL"), "vpn.example.com via Update URL")
        let endpointCheck = CheckResult(
            id: "wg.endpoint",
            category: "WireGuard",
            title: "Endpoint für Client-Profile",
            state: .info,
            desired: "öffentliche IP, sonst lokale IP (oder manuell)",
            actual: "Benutzer:51820 (lokale IP)"
        )
        XCTAssertEqual(endpointCheck.localized(for: .english).actual, "Benutzer:51820 (local IP)")
    }

    func testHealthyCheckCatalogHasEnglishDisplayStrings() {
        let system = makeHealthySystem()
        let results = CheckEvaluator(paths: system.paths).evaluate(
            state: system.state,
            runner: system.runner,
            runtime: system.runtime,
            isRoot: false
        )
        assertEnglishDisplayStrings(results)
    }

    func testBrokenCheckCatalogHasEnglishDisplayStrings() {
        let system = makeHealthySystem()
        let runner = system.runner
        runner.stubOutput("/usr/sbin/sshd", ["-T", "-f", system.paths.sshMainConfigURL.path],
                          "passwordauthentication yes\nkbdinteractiveauthentication no\npubkeyauthentication yes\npermitrootlogin yes\nallowusers alice\n")
        runner.stubOutput("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"],
                          "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\nlaunchd 1 root 6u IPv6 0x2 0t0 TCP *:5900 (LISTEN)\n")
        runner.stubOutput("/bin/launchctl", ["print-disabled", "system"],
                          "\"com.apple.screensharing\" => enabled\n\"com.openssh.sshd\" => disabled\n")
        runner.stubOutput("/usr/bin/pmset", ["-g", "custom"], "AC Power:\n sleep 1\n womp 0\n autorestart 0\n")
        runner.stubOutput("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"],
                          "Firewall is disabled. (State = 0)\n")
        runner.stubOutput("/usr/bin/fdesetup", ["status"], "FileVault is On.\n")
        writeFile(system.paths.sshDropInURL, "AllowUsers alice\n")

        let results = CheckEvaluator(paths: system.paths).evaluate(
            state: system.state,
            runner: runner,
            runtime: system.runtime,
            isRoot: false
        )
        assertEnglishDisplayStrings(results)
    }

    private func assertEnglishDisplayStrings(
        _ results: [CheckResult],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let localizer = AppLocalizer(language: .english)
        let germanPattern = #"\b(Feature ist aus|nicht|fehlt|Benutzer|Benutzername|Passwort|Update-URL|Bildschirmfreigabe|Remote-Zugang|Einstellungen|Systemeinstellungen|Konfiguration|Tunnelstatus|Tunnel nicht|Tunnel-Konfiguration|Tunnel-Interface|Öffentliche|lokale|Hintergrunddienst|Wird|geprüft|Dienst|lauscht|Schlüssel|Datei|Fehler|Warnung|Hinweis|Sollzustand|aktiviert|deaktiviert|erkannt|veraltet|ermittelt|Prüfen|prüfen|manuell|über|mit|aktiv)\b"#
        for check in results {
            let localized = localizer.check(check)
            let values = [localized.title, localized.desired, localized.actual] + (localized.hint.map { [$0] } ?? [])
            for value in values {
                XCTAssertTrue(
                    value.range(of: germanPattern, options: .regularExpression) == nil,
                    "\(check.id) still contains German: \(value)",
                    file: file,
                    line: line
                )
            }
        }
    }

    func testEndpointLabelsAreLocalized() {
        XCTAssertEqual(EndpointSource.publicIP.localizedLabel(for: .english), "public IP")
        XCTAssertEqual(EndpointSource.localIP.localizedLabel(for: .german), "lokale IP")
    }

    func testAdditionalEventsErrorsAndHintsAreLocalized() {
        let localizer = AppLocalizer(language: .english)
        XCTAssertEqual(localizer.text("DynDNS-Update"), "DynDNS update")
        XCTAssertEqual(localizer.text("WireGuard-Werkzeuge fehlen: wireguard-go, wg"),
                       "WireGuard tools are missing: wireguard-go, wg")
        XCTAssertEqual(localizer.text("wireguard-go beendete sich (Status 1)"),
                       "wireguard-go exited (status 1)")
        XCTAssertEqual(localizer.text("wireguard-go beendete sich (Status 1); Neustart wird versucht."),
                       "wireguard-go exited (status 1); restarting.")
        XCTAssertEqual(localizer.text("Tunnel-Konfiguration geschrieben"), "Tunnel configuration written")
        XCTAssertEqual(localizer.text("WireGuard-Tunnel gestartet (utun9)"), "WireGuard tunnel started (utun9)")
        XCTAssertEqual(localizer.text("WireGuard-Tunnel gestoppt (deaktiviert)"),
                       "WireGuard tunnel stopped (disabled)")
        XCTAssertEqual(localizer.text("WireGuard-Peers konnten nicht angewendet werden: failed"),
                       "WireGuard peers could not be applied: failed")
        XCTAssertEqual(localizer.text("API-Anfrage konnte nicht verarbeitet werden"),
                       "API request could not be processed")
        XCTAssertEqual(localizer.text("Peer-Credentials konnten nicht gelesen werden"),
                       "Peer credentials could not be read")
        XCTAssertEqual(localizer.text("Socket-Timeout"), "Socket timeout")
        XCTAssertEqual(
            localizer.text("Fehler: Temporäre Datei konnte nicht sicher erstellt werden: /tmp/x"),
            "Error: The temporary file could not be created safely: /tmp/x"
        )
        let hint = "Portfreigabe UDP 51820 im Router auf 192.168.1.10 einrichten (manuell). Bis dahin verwenden Client-Profile die lokale IP 192.168.1.10. Letzte Probe: keine UDP-Probe auf Port 51820 empfangen."
        XCTAssertEqual(
            localizer.text(hint),
            "Set up UDP 51820 port forwarding in the router to 192.168.1.10 (manually). Until then, client profiles use the local IP 192.168.1.10. Last probe: no UDP probe received on port 51820."
        )
    }
}
