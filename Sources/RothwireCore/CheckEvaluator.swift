import Foundation

/// Evaluates the complete check catalogue against the current system.
/// All checks are read-only; repairs happen in `Reconciler`.
public struct CheckEvaluator: Sendable {
    public let paths: RothwirePaths
    public let tools: ToolPaths
    private let openCodeVersionCache: OpenCodeVersionCache

    public init(paths: RothwirePaths, tools: ToolPaths? = nil) {
        self.paths = paths
        self.tools = tools ?? ToolPaths(directory: paths.toolsDirectory)
        self.openCodeVersionCache = OpenCodeVersionCache()
    }

    public func evaluate(
        state: DesiredState,
        runner: CommandRunning,
        runtime: WireGuardRuntime? = nil,
        wireguardLastError: String? = nil,
        endpoint: EndpointInfo? = nil,
        dyndns: DynDNSStatus? = nil,
        isRoot: Bool = geteuid() == 0,
        now: Date = Date()
    ) -> [CheckResult] {
        let toolkit = SystemToolkit(runner: runner, paths: paths, tools: tools)
        var results: [CheckResult] = []
        results += sshChecks(state: state, t: toolkit, isRoot: isRoot)
        results += vncChecks(state: state, t: toolkit, isRoot: isRoot)
        results += wireguardChecks(state: state, t: toolkit, runtime: runtime, lastError: wireguardLastError, endpoint: endpoint, dyndns: dyndns, isRoot: isRoot, now: now)
        results += dyndnsChecks(state: state, endpoint: endpoint, dyndns: dyndns)
        results += opencodeChecks(state: state, t: toolkit, runner: runner, now: now)
        results += macChecks(state: state, t: toolkit)
        results += conflictChecks(state: state, t: toolkit, runtime: runtime, isRoot: isRoot)
        return results
    }

    // MARK: - Helpers

    private func make(
        _ id: String,
        _ category: String,
        _ title: String,
        feature: Feature? = nil,
        state: CheckState,
        desired: String,
        actual: String,
        hint: String? = nil,
        canFix: Bool = false
    ) -> CheckResult {
        CheckResult(
            id: id,
            category: category,
            title: title,
            feature: feature,
            state: state,
            desired: desired,
            actual: actual,
            hint: hint,
            canFix: canFix
        )
    }

    private func disabledCopy(_ result: CheckResult, feature: Feature?) -> CheckResult {
        var copy = result
        copy.state = .disabled
        copy.actual = "Feature ist aus"
        copy.hint = nil
        copy.canFix = false
        if let feature { copy.feature = feature }
        return copy
    }

    // MARK: - SSH

    private func sshChecks(state: DesiredState, t: SystemToolkit, isRoot: Bool) -> [CheckResult] {
        var out: [CheckResult] = []
        let users = state.users
        let wanted = SystemToolkit.renderSSHDDropIn(users: users)

        // Include directive in the main sshd_config.
        switch t.sshConfigIncludesDropIn() {
        case .some(true):
            out.append(make("ssh.include", "SSH", "Include in sshd_config", feature: .ssh, state: .ok,
                            desired: "sshd_config.d wird eingebunden", actual: "Include vorhanden"))
        case .some(false):
            out.append(make("ssh.include", "SSH", "Include in sshd_config", feature: .ssh, state: .error,
                            desired: "sshd_config.d wird eingebunden", actual: "Include fehlt",
                            hint: "In /etc/ssh/sshd_config die Zeile „Include /etc/ssh/sshd_config.d/*“ ergänzen. Systemdateien werden nicht automatisch verändert."))
        case .none:
            out.append(make("ssh.include", "SSH", "Include in sshd_config", feature: .ssh, state: .error,
                            desired: "sshd_config.d wird eingebunden", actual: "sshd_config nicht lesbar"))
        }

        // Drop-in file.
        if let data = try? Data(contentsOf: paths.sshDropInURL), let text = String(data: data, encoding: .utf8) {
            if text == wanted {
                out.append(make("ssh.config", "SSH", "SSH-Drop-in", feature: .ssh, state: .ok,
                                desired: "Key-only-Konfiguration für \(users.joined(separator: ", "))", actual: "entspricht dem Sollzustand"))
            } else {
                out.append(make("ssh.config", "SSH", "SSH-Drop-in", feature: .ssh, state: .error,
                                desired: "Key-only-Konfiguration für \(users.joined(separator: ", "))", actual: "weicht vom Sollzustand ab",
                                hint: "Drop-in wird neu geschrieben.", canFix: true))
            }
        } else if FileManager.default.fileExists(atPath: paths.sshDropInURL.path) {
            out.append(make("ssh.config", "SSH", "SSH-Drop-in", feature: .ssh, state: .error,
                            desired: "Key-only-Konfiguration", actual: "Datei nicht lesbar",
                            hint: "Drop-in wird neu geschrieben.", canFix: true))
        } else {
            out.append(make("ssh.config", "SSH", "SSH-Drop-in", feature: .ssh, state: .error,
                            desired: "Key-only-Konfiguration", actual: "Datei fehlt",
                            hint: "Drop-in wird angelegt.", canFix: true))
        }

        // Effective sshd configuration.
        let effective = t.sshdEffectiveConfig()
        if !effective.ok {
            let failure = effective.error ?? "unbekannter Fehler"
            let unprivileged = !isRoot && failure.contains("no hostkeys")
            out.append(make("ssh.effective", "SSH", "Effektive sshd-Konfiguration", feature: .ssh,
                            state: unprivileged ? .info : .error,
                            desired: "Key-only-Anmeldung, AllowUsers \(users.joined(separator: " "))",
                            actual: unprivileged ? "nicht prüfbar ohne Root (sshd -T benötigt Zugriff auf die Hostkeys)" : "sshd -T fehlgeschlagen: \(failure)",
                            hint: unprivileged ? "Wird vom Hintergrunddienst geprüft." : "Konfiguration mit „sshd -t“ prüfen."))
        } else {
            let v = effective.values
            let wrong = SystemToolkit.sshdMismatches(values: v, users: users)
            let allow = (v["allowusers"] ?? "").split(separator: " ").map(String.init)
            if wrong.isEmpty {
                out.append(make("ssh.effective", "SSH", "Effektive sshd-Konfiguration", feature: .ssh, state: .ok,
                                desired: "Key-only-Anmeldung, AllowUsers \(users.joined(separator: " "))",
                                actual: "Key-only, AllowUsers \(allow.joined(separator: " "))"))
            } else {
                out.append(make("ssh.effective", "SSH", "Effektive sshd-Konfiguration", feature: .ssh, state: .error,
                                desired: "Key-only-Anmeldung, AllowUsers \(users.joined(separator: " "))",
                                actual: wrong.joined(separator: ", "),
                                hint: "Drop-in schreiben und sshd per SIGHUP neu laden.",
                                canFix: t.sshConfigIncludesDropIn() == true))
            }
        }

        // Service and listener. When SSH is disabled, the desired state is
        // the inverse: the service must be disabled and port 22 must be closed.
        let serviceDisabled = t.isServiceDisabled("com.openssh.sshd")
        let listening = (t.portListening(22) ?? false) || (!isRoot && t.tcpConnectProbe(22))
        if state.features.ssh {
            if serviceDisabled {
                out.append(make("ssh.service", "SSH", "Remote Login", feature: .ssh, state: .error,
                                desired: "aktiv, Port 22 lauscht", actual: "Dienst ist deaktiviert",
                                hint: "Remote Login wird aktiviert.", canFix: true))
            } else if !listening {
                out.append(make("ssh.service", "SSH", "Remote Login", feature: .ssh, state: .error,
                                desired: "aktiv, Port 22 lauscht", actual: "aktiviert, aber Port 22 lauscht nicht",
                                hint: "Dienst wird gestartet.", canFix: true))
            } else {
                out.append(make("ssh.service", "SSH", "Remote Login", feature: .ssh, state: .ok,
                                desired: "aktiv, Port 22 lauscht", actual: "aktiv, Port 22 lauscht"))
            }
        } else {
            let healthy = serviceDisabled && !listening
            let actual: String
            if serviceDisabled && !listening {
                actual = "deaktiviert, Port 22 geschlossen"
            } else if !serviceDisabled && !listening {
                actual = "Dienst ist aktiviert"
            } else if serviceDisabled && listening {
                actual = "Port 22 lauscht"
            } else {
                actual = "Dienst ist aktiviert, Port 22 lauscht"
            }
            out.append(make("ssh.service", "SSH", "Remote Login", feature: .ssh,
                            state: healthy ? .ok : .error,
                            desired: "deaktiviert, Port 22 geschlossen", actual: actual,
                            hint: healthy ? nil : "Remote Login wird deaktiviert.", canFix: !healthy))
        }

        // Per-user access.
        for user in users {
            out.append(sshUserCheck(user: user, t: t))
            out.append(sshPostQuantumCheck(user: user, t: t))
        }
        if users.isEmpty {
            out.append(make("ssh.users", "SSH", "SSH-Benutzer", feature: .ssh, state: .error,
                            desired: "mindestens ein Benutzer", actual: "keine Benutzer konfiguriert",
                            hint: "In den Einstellungen Benutzer hinzufügen."))
        }

        if !state.features.ssh {
            return out.map { result in
                result.id == "ssh.service" ? result : disabledCopy(result, feature: .ssh)
            }
        }
        return out
    }

    private func sshUserCheck(user: String, t: SystemToolkit) -> CheckResult {
        let id = "ssh.user.\(user)"
        let title = "SSH-Zugang \(user)"
        let desired = "Benutzer \(user) mit hinterlegtem Public Key"
        guard let home = t.homeDirectory(of: user), let uid = t.userID(of: user) else {
            return make(id, "SSH", title, feature: .ssh, state: .error, desired: desired,
                        actual: "Benutzerkonto existiert nicht",
                        hint: "Benutzer \(user) ist auf diesem Mac nicht angelegt.")
        }
        let sshDir = home + "/.ssh"
        let keysPath = sshDir + "/authorized_keys"
        let fm = FileManager.default
        do {
            let dirAttrs = try fm.attributesOfItem(atPath: sshDir)
            let keyAttrs = try fm.attributesOfItem(atPath: keysPath)
            let data = try Data(contentsOf: URL(fileURLWithPath: keysPath))
            let content = String(decoding: data, as: UTF8.self)
            let entries = content.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            guard !entries.isEmpty else {
                return make(id, "SSH", title, feature: .ssh, state: .error, desired: desired,
                            actual: "authorized_keys ist leer",
                            hint: "Öffentlichen Schlüssel in \(keysPath) hinterlegen.")
            }
            let dirMode = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            let keyMode = (keyAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            let owner = (keyAttrs[.ownerAccountID] as? NSNumber)?.intValue ?? -1
            var problems: [String] = []
            if dirMode & 0o022 != 0 { problems.append("~/.ssh ist für Gruppe/Andere beschreibbar (\(String(dirMode, radix: 8)))") }
            if keyMode & 0o022 != 0 { problems.append("authorized_keys ist für Gruppe/Andere beschreibbar (\(String(keyMode, radix: 8)))") }
            if owner != uid { problems.append("authorized_keys gehört nicht \(user)") }
            if problems.isEmpty {
                return make(id, "SSH", title, feature: .ssh, state: .ok, desired: desired,
                            actual: "\(entries.count) Schlüssel hinterlegt")
            }
            return make(id, "SSH", title, feature: .ssh, state: .error, desired: desired,
                        actual: problems.joined(separator: "; "),
                        hint: "chmod 700 ~/.ssh; chmod 600 ~/.ssh/authorized_keys")
        } catch {
            // A foreign home directory that is not readable for us (e.g. mode 700
            // without ACL) must not be reported as "no keys" in unprivileged mode.
            let homeErr = pathErrno(home)
            if homeErr == EACCES || homeErr == EPERM || pathErrno(sshDir) == EACCES || pathErrno(keysPath) == EACCES {
                return make(id, "SSH", title, feature: .ssh, state: .info, desired: desired,
                            actual: "nicht lesbar ohne Root",
                            hint: "Wird vom Hintergrunddienst geprüft.")
            }
            if homeErr == ENOENT || pathErrno(sshDir) == ENOENT {
                return make(id, "SSH", title, feature: .ssh, state: .error, desired: desired,
                            actual: "Kein ~/.ssh-Verzeichnis",
                            hint: "Öffentlichen Schlüssel in \(keysPath) hinterlegen.")
            }
            if pathErrno(keysPath) == ENOENT {
                return make(id, "SSH", title, feature: .ssh, state: .error, desired: desired,
                            actual: "Keine authorized_keys",
                            hint: "Öffentlichen Schlüssel in \(keysPath) hinterlegen.")
            }
            return make(id, "SSH", title, feature: .ssh, state: .error, desired: desired,
                        actual: "nicht prüfbar: \(error.localizedDescription)")
        }
    }

    private func sshPostQuantumCheck(user: String, t: SystemToolkit) -> CheckResult {
        let id = "ssh.user.\(user).pq"
        let title = "Post-Quantum-SSH-Schlüssel \(user)"
        let desired = "Mindestens ein Post-Quantum-Schlüssel"
        guard let home = t.homeDirectory(of: user) else {
            return make(id, "SSH", title, feature: .ssh, state: .info, desired: desired,
                        actual: "Benutzerkonto oder Home-Verzeichnis nicht lesbar",
                        hint: "Wird vom Hintergrunddienst geprüft.")
        }
        let keysPath = home + "/.ssh/authorized_keys"
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: keysPath))
            let analysis = SSHKeyAlgorithms.analyze(String(decoding: data, as: UTF8.self))
            if analysis.entryCount == 0 {
                return make(id, "SSH", title, feature: .ssh, state: .info, desired: desired,
                            actual: "Keine Schlüssel zur Prüfung")
            }
            if analysis.unknownCount > 0 {
                return make(id, "SSH", title, feature: .ssh, state: .warning, desired: desired,
                            actual: "\(analysis.unknownCount) Schlüssel mit unbekanntem Algorithmus",
                            hint: "Unbekannte Algorithmusnamen prüfen oder durch unterstützte Hybrid-Schlüssel ersetzen.")
            }
            if analysis.classicalCount > 0 {
                return make(id, "SSH", title, feature: .ssh, state: .warning, desired: desired,
                            actual: "\(analysis.classicalCount) klassische Schlüssel, \(analysis.postQuantumCount) Post-Quantum-Schlüssel",
                            hint: "Verwende ssh-mldsa44-ed25519 oder ssh-mldsa87-p384 und entferne klassische Schlüssel.")
            }
            return make(id, "SSH", title, feature: .ssh, state: .ok, desired: desired,
                        actual: "\(analysis.postQuantumCount) Post-Quantum-Hybrid-Schlüssel")
        } catch {
            return make(id, "SSH", title, feature: .ssh, state: .info, desired: desired,
                        actual: "nicht lesbar ohne Root",
                        hint: "Wird vom Hintergrunddienst geprüft.")
        }
    }

    // MARK: - VNC

    private func vncChecks(state: DesiredState, t: SystemToolkit, isRoot: Bool) -> [CheckResult] {
        var out: [CheckResult] = []

        // The launchd job is socket-activated (launchd listens on 5900 itself),
        // so only the launchd override and the listening port are meaningful.
        // When VNC is disabled, both values must be in the off state instead.
        let disabled = t.isServiceDisabled("com.apple.screensharing")
        if state.features.vnc {
            if disabled {
                out.append(make("vnc.service", "VNC", "Bildschirmfreigabe", feature: .vnc, state: .error,
                                desired: "Dienst aktiviert", actual: "Dienst ist deaktiviert",
                                hint: "Bildschirmfreigabe wird aktiviert (ggf. in den Systemeinstellungen bestätigen).", canFix: true))
            } else {
                out.append(make("vnc.service", "VNC", "Bildschirmfreigabe", feature: .vnc, state: .ok,
                                desired: "Dienst aktiviert", actual: "Dienst aktiviert (launchd)"))
            }
        } else {
            out.append(make("vnc.service", "VNC", "Bildschirmfreigabe", feature: .vnc,
                            state: disabled ? .ok : .error,
                            desired: "deaktiviert",
                            actual: disabled ? "deaktiviert" : "Dienst ist aktiviert",
                            hint: disabled ? nil : "Bildschirmfreigabe wird deaktiviert.", canFix: !disabled))
        }

        let listening = (t.portListening(5900) ?? false) || (!isRoot && t.tcpConnectProbe(5900))
        if state.features.vnc {
            if listening {
                out.append(make("vnc.listen", "VNC", "VNC-Port", feature: .vnc, state: .ok,
                                desired: "Port 5900 lauscht", actual: "Port 5900 lauscht"))
            } else {
                out.append(make("vnc.listen", "VNC", "VNC-Port", feature: .vnc, state: .error,
                                desired: "Port 5900 lauscht", actual: "Port 5900 lauscht nicht",
                                hint: "Bildschirmfreigabe starten.", canFix: true))
            }
        } else {
            out.append(make("vnc.listen", "VNC", "VNC-Port", feature: .vnc,
                            state: listening ? .error : .ok,
                            desired: "Port 5900 geschlossen",
                            actual: listening ? "Port 5900 lauscht" : "Port 5900 geschlossen",
                            hint: listening ? "Bildschirmfreigabe wird deaktiviert." : nil, canFix: listening))
        }

        // User ACL: access must exactly match the configured users.
        let aclStatus = t.screenSharingACLGroupStatus()
        if aclStatus.exists == nil {
            out.append(make("vnc.users", "VNC", "VNC-Zugriff", feature: .vnc, state: .error,
                            desired: "Zugriff für \(state.users.joined(separator: ", "))",
                            actual: "nicht prüfbar: \(aclStatus.error ?? "unbekannter Fehler")",
                            hint: "ACL-Prüfung wiederholen.", canFix: false))
        } else if aclStatus.exists == false {
            out.append(make("vnc.users", "VNC", "VNC-Zugriff", feature: .vnc, state: .error,
                            desired: "Zugriff für \(state.users.joined(separator: ", "))",
                            actual: "keine Einschränkungsgruppe",
                            hint: "ACL-Gruppe wird erstellt.", canFix: true))
        } else if let members = t.screenSharingACLMembers() {
            let missing = state.users.filter { !members.contains($0) }
            let extra = members.filter { !state.users.contains($0) }
            if missing.isEmpty && extra.isEmpty {
                out.append(make("vnc.users", "VNC", "VNC-Zugriff", feature: .vnc, state: .ok,
                                desired: "Zugriff für \(state.users.joined(separator: ", "))",
                                actual: "Zugriff für \(state.users.joined(separator: ", "))"))
            } else {
                var problems: [String] = []
                if !missing.isEmpty { problems.append("fehlt: \(missing.joined(separator: ", "))") }
                if !extra.isEmpty { problems.append("zusätzlich: \(extra.joined(separator: ", "))") }
                out.append(make("vnc.users", "VNC", "VNC-Zugriff", feature: .vnc, state: .error,
                                desired: "Zugriff für \(state.users.joined(separator: ", "))",
                                actual: problems.joined(separator: ", "),
                                hint: "ACL-Mitgliedschaft wird an den Sollzustand angeglichen.", canFix: true))
            }
        } else {
            out.append(make("vnc.users", "VNC", "VNC-Zugriff", feature: .vnc, state: .error,
                            desired: "Zugriff für \(state.users.joined(separator: ", "))",
                            actual: "ACL-Mitgliedschaft nicht lesbar",
                            hint: "ACL-Prüfung wiederholen.", canFix: false))
        }

        if let displays = t.displayCount() {
            if displays > 0 {
                out.append(make("vnc.display", "VNC", "Display", feature: .vnc, state: .ok,
                                desired: "Display vorhanden", actual: "\(displays) Display(s) erkannt"))
            } else {
                out.append(make("vnc.display", "VNC", "Display", feature: .vnc, state: .warning,
                                desired: "Display vorhanden", actual: "kein Display erkannt",
                                hint: "Bei Headless-Betrieb kann die Bildschirmfreigabe schwarz bleiben; ggf. Dummy-Display verwenden."))
            }
        } else {
            out.append(make("vnc.display", "VNC", "Display", feature: .vnc, state: .info,
                            desired: "Display vorhanden", actual: "nicht prüfbar"))
        }

        if !state.features.vnc {
            return out.map { result in
                if result.id == "vnc.service" || result.id == "vnc.listen" { return result }
                return disabledCopy(result, feature: .vnc)
            }
        }
        return out
    }

    // MARK: - WireGuard

    private func wireguardChecks(
        state: DesiredState,
        t: SystemToolkit,
        runtime: WireGuardRuntime?,
        lastError: String?,
        endpoint: EndpointInfo?,
        dyndns: DynDNSStatus?,
        isRoot: Bool,
        now: Date
    ) -> [CheckResult] {
        var out: [CheckResult] = []

        let missing = t.tools.missingTools
        if missing.isEmpty {
            out.append(make("wg.tools", "WireGuard", "WireGuard-Werkzeuge", feature: .wireguard, state: .ok,
                            desired: "wireguard-go und wg vorhanden", actual: "vorhanden in \(paths.toolsDirectory.path)"))
        } else {
            out.append(make("wg.tools", "WireGuard", "WireGuard-Werkzeuge", feature: .wireguard, state: .error,
                            desired: "wireguard-go und wg vorhanden", actual: "fehlen: \(missing.joined(separator: ", "))",
                            hint: "Paket neu installieren."))
        }

        let address = Cidr4(state.wireguard.address)
        let addressIP = address?.ip ?? state.wireguard.address

        if let runtime, address != nil {
            let hasAddress = t.interfaceHasAddress(runtime.interface, ip: addressIP) ?? false
            if hasAddress {
                out.append(make("wg.interface", "WireGuard", "Tunnel-Interface", feature: .wireguard, state: .ok,
                                desired: "\(runtime.interface) mit \(addressIP) aktiv",
                                actual: "\(runtime.interface), \(addressIP), UDP \(runtime.listenPort)"))
            } else {
                out.append(make("wg.interface", "WireGuard", "Tunnel-Interface", feature: .wireguard, state: .error,
                                desired: "\(runtime.interface) mit \(addressIP) aktiv",
                                actual: "\(runtime.interface) ohne Adresse \(addressIP)",
                                hint: "Tunnel wird neu aufgebaut.", canFix: true))
            }
        } else if !isRoot {
            out.append(make("wg.interface", "WireGuard", "Tunnel-Interface", feature: .wireguard, state: .info,
                            desired: "Interface aktiv", actual: "Tunnelstatus nicht verfügbar",
                            hint: "Wird vom Hintergrunddienst geprüft (oder mit Root ausführen)."))
        } else {
            let hint = lastError.map { "Letzter Fehler: \($0)" } ?? "Tunnel wird gestartet."
            out.append(make("wg.interface", "WireGuard", "Tunnel-Interface", feature: .wireguard, state: .error,
                            desired: "Interface aktiv", actual: "Tunnel nicht aktiv",
                            hint: hint, canFix: true))
        }

        // Config file on disk.
        let wanted = WireGuardConfig.renderServerConf(state)
        let configURL = paths.wireguardConfigURL
        let desiredConfig = "\(configURL.path) (0600, root)"
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: configURL.path)
            let data = try Data(contentsOf: configURL)
            if let text = String(data: data, encoding: .utf8) {
                let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
                let owner = (attrs[.ownerAccountID] as? NSNumber)?.intValue ?? -1
                var problems: [String] = []
                if text != wanted { problems.append("Inhalt weicht vom Sollzustand ab") }
                if mode & 0o077 != 0 { problems.append("Rechte zu offen (\(String(mode, radix: 8)))") }
                if isRoot && owner != 0 { problems.append("gehört nicht root") }
                if problems.isEmpty {
                    out.append(make("wg.config", "WireGuard", "Tunnel-Konfiguration", feature: .wireguard, state: .ok,
                                    desired: desiredConfig, actual: "aktuell"))
                } else {
                    out.append(make("wg.config", "WireGuard", "Tunnel-Konfiguration", feature: .wireguard, state: .error,
                                    desired: desiredConfig, actual: problems.joined(separator: "; "),
                                    hint: "Konfiguration wird neu geschrieben.", canFix: true))
                }
            } else {
                out.append(make("wg.config", "WireGuard", "Tunnel-Konfiguration", feature: .wireguard, state: .error,
                                desired: desiredConfig, actual: "nicht lesbar als Text",
                                hint: "Konfiguration wird neu geschrieben.", canFix: true))
            }
        } catch {
            let err = pathErrno(configURL.path)
            if (err == EACCES || err == EPERM) && !isRoot {
                out.append(make("wg.config", "WireGuard", "Tunnel-Konfiguration", feature: .wireguard, state: .info,
                                desired: desiredConfig, actual: "nicht lesbar ohne Root",
                                hint: "Wird vom Hintergrunddienst geprüft."))
            } else if err == ENOENT {
                out.append(make("wg.config", "WireGuard", "Tunnel-Konfiguration", feature: .wireguard, state: .error,
                                desired: desiredConfig, actual: "Datei fehlt",
                                hint: "Konfiguration wird geschrieben.", canFix: true))
            } else if (err == EACCES || err == EPERM) && isRoot {
                out.append(make("wg.config", "WireGuard", "Tunnel-Konfiguration", feature: .wireguard, state: .error,
                                desired: desiredConfig, actual: "nicht lesbar (Rechte auf \(configURL.deletingLastPathComponent().path) prüfen)",
                                hint: "Konfiguration wird neu geschrieben.", canFix: true))
            } else {
                out.append(make("wg.config", "WireGuard", "Tunnel-Konfiguration", feature: .wireguard, state: .error,
                                desired: desiredConfig, actual: "nicht prüfbar: \(error.localizedDescription)"))
            }
        }

        // UDP listener.
        let portListening = t.portListening(state.wireguard.listenPort, proto: "udp") ?? false
        if portListening {
            out.append(make("wg.port", "WireGuard", "UDP-Port", feature: .wireguard, state: .ok,
                            desired: "UDP \(state.wireguard.listenPort) gebunden", actual: "UDP \(state.wireguard.listenPort) gebunden"))
        } else if !isRoot && runtime == nil {
            out.append(make("wg.port", "WireGuard", "UDP-Port", feature: .wireguard, state: .info,
                            desired: "UDP \(state.wireguard.listenPort) gebunden", actual: "nicht prüfbar ohne Root",
                            hint: "Wird vom Hintergrunddienst geprüft."))
        } else {
            out.append(make("wg.port", "WireGuard", "UDP-Port", feature: .wireguard, state: .error,
                            desired: "UDP \(state.wireguard.listenPort) gebunden", actual: "UDP-Port nicht gebunden",
                            hint: "Tunnel wird gestartet.", canFix: true))
        }

        // Public IP and reachability through the public IP (probe done by the daemon).
        let port = state.wireguard.listenPort
        let reachable = endpoint?.port == port ? endpoint?.publicReachable : nil
        if let publicIP = endpoint?.publicIP {
            out.append(make("wg.publicip", "WireGuard", "Öffentliche IP", feature: .wireguard, state: .ok,
                            desired: "öffentliche IPv4 ermittelt", actual: publicIP))
            switch reachable {
            case .some(true):
                out.append(make("wg.endpoint.reachable", "WireGuard", "Endpoint über öffentliche IP erreichbar", feature: .wireguard, state: .ok,
                                desired: "UDP \(port) über \(publicIP) erreichbar",
                                actual: "erreichbar über \(publicIP):\(port)"))
            case .some(false):
                let localTarget = endpoint?.localIP ?? "die lokale IP"
                var hint = "Portfreigabe UDP \(port) im Router auf \(localTarget) einrichten (manuell)."
                if let localIP = endpoint?.localIP {
                    hint += " Bis dahin verwenden Client-Profile die lokale IP \(localIP)."
                } else {
                    hint += " Ohne Freigabe ist der Endpoint von aussen nicht erreichbar."
                }
                if let detail = endpoint?.detail, !detail.isEmpty {
                    hint += " Letzte Probe: \(detail)."
                }
                out.append(make("wg.endpoint.reachable", "WireGuard", "Endpoint über öffentliche IP erreichbar", feature: .wireguard, state: .warning,
                                desired: "UDP \(port) über \(publicIP) erreichbar",
                                actual: "nicht erreichbar über \(publicIP):\(port)",
                                hint: hint))
            case .none:
                out.append(make("wg.endpoint.reachable", "WireGuard", "Endpoint über öffentliche IP erreichbar", feature: .wireguard, state: .info,
                                desired: "UDP \(port) über \(publicIP) erreichbar",
                                actual: "noch nicht geprüft",
                                hint: "Wird vom Hintergrunddienst geprüft."))
            }
        } else {
            out.append(make("wg.publicip", "WireGuard", "Öffentliche IP", feature: .wireguard, state: .info,
                            desired: "öffentliche IPv4 ermittelt", actual: "nicht ermittelbar",
                            hint: "Ermittlung über api.ipify.org, ifconfig.me und icanhazip.com; Internetverbindung prüfen."))
            out.append(make("wg.endpoint.reachable", "WireGuard", "Endpoint über öffentliche IP erreichbar", feature: .wireguard, state: .info,
                            desired: "UDP \(port) über die öffentliche IP erreichbar",
                            actual: "nicht prüfbar (öffentliche IP unbekannt)",
                            hint: "Wird geprüft, sobald die öffentliche IP ermittelbar ist."))
        }

        // Endpoint for client profiles: manual override, public IP if reachable, else local IP.
        let resolved = WireGuardConfig.resolveEndpoint(settings: state.wireguard, info: endpoint, dynDNS: state.dynDNS)
        let endpointDisplay = "\(resolved.host):\(resolved.port) (\(resolved.source.label))"
        let endpointDesired = "öffentliche IP, sonst lokale IP (oder manuell)"
        switch resolved.source {
        case .manual, .publicIP, .dyndns:
            out.append(make("wg.endpoint", "WireGuard", "Endpoint für Client-Profile", feature: .wireguard, state: .ok,
                            desired: endpointDesired, actual: endpointDisplay))
        case .localIP:
            out.append(make("wg.endpoint", "WireGuard", "Endpoint für Client-Profile", feature: .wireguard, state: .info,
                            desired: endpointDesired, actual: endpointDisplay,
                            hint: "Öffentliche IP nicht erreichbar – Client-Profile verwenden die lokale IP."))
        case .wireguardIP:
            out.append(make("wg.endpoint", "WireGuard", "Endpoint für Client-Profile", feature: .wireguard, state: .warning,
                            desired: endpointDesired,
                            actual: "nicht ermittelbar (Fallback: \(resolved.host))",
                            hint: "Weder öffentliche noch lokale IP ermittelbar – Client-Profile verwenden die WireGuard-IP \(resolved.host)."))
        }

        // Per-peer runtime.
        for peer in state.peers {
            let title = "Client \(peer.name)"
            let id = "wg.peer.\(peer.id.uuidString)"
            guard let runtime else {
                out.append(make(id, "WireGuard", title, feature: .wireguard, state: .info,
                                desired: "Handshake aktuell", actual: "Tunnel nicht aktiv"))
                continue
            }
            guard let live = runtime.peers.first(where: { $0.publicKey == peer.publicKey }) else {
                out.append(make(id, "WireGuard", title, feature: .wireguard, state: .warning,
                                desired: "Handshake aktuell", actual: "nicht in der laufenden Konfiguration",
                                hint: "Konfiguration anwenden (Client neu speichern oder Dienst neu starten)."))
                continue
            }
            let traffic = "↓ \(formatBytes(live.rxBytes)) ↑ \(formatBytes(live.txBytes))"
            if let handshake = live.latestHandshake {
                let age = now.timeIntervalSince(handshake)
                if age < 180 {
                    out.append(make(id, "WireGuard", title, feature: .wireguard, state: .ok,
                                    desired: "Handshake aktuell", actual: "verbunden, Handshake vor \(formatDuration(age)), \(traffic)"))
                } else {
                    out.append(make(id, "WireGuard", title, feature: .wireguard, state: .info,
                                    desired: "Handshake aktuell", actual: "nicht verbunden, letzter Handshake vor \(formatDuration(age)), \(traffic)"))
                }
            } else {
                out.append(make(id, "WireGuard", title, feature: .wireguard, state: .info,
                                desired: "Handshake aktuell", actual: "noch keine Verbindung",
                                hint: "Portfreigabe UDP \(state.wireguard.listenPort) im Router und Endpoint prüfen."))
            }
        }

        if !state.features.wireguard {
            return out.map { disabledCopy($0, feature: .wireguard) }
        }
        return out
    }

    // MARK: - DynDNS

    /// Checks for the optional DynDNS update (shown on the DynDNS page).
    private func dyndnsChecks(state: DesiredState, endpoint: EndpointInfo?, dyndns: DynDNSStatus?) -> [CheckResult] {
        guard state.dynDNS.enabled else { return [] }
        var out: [CheckResult] = []
        if let problem = state.dynDNS.validationError {
            out.append(make("dyndns.config", "DynDNS", "DynDNS-Konfiguration", state: .error,
                            desired: "Update-URL und Hostname gültig", actual: problem,
                            hint: "Update-URL, Hostname sowie Benutzername und Passwort prüfen."))
        } else {
            out.append(make("dyndns.config", "DynDNS", "DynDNS-Konfiguration", state: .ok,
                            desired: "Update-URL und Hostname gültig",
                            actual: "\(state.dynDNS.trimmedHostname) über \(state.dynDNS.displayUpdateHost)"))
        }
        if let status = dyndns, let ok = status.ok {
            if ok, let ip = status.ip {
                if let publicIP = endpoint?.publicIP, !publicIP.isEmpty, publicIP != ip {
                    out.append(make("dyndns.update", "DynDNS", "DynDNS-Update", state: .warning,
                                    desired: "Hostname zeigt auf die aktuelle öffentliche IP",
                                    actual: "aktualisiert auf \(ip), öffentliche IP ist jetzt \(publicIP)",
                                    hint: "Wird beim nächsten Durchlauf aktualisiert."))
                } else {
                    out.append(make("dyndns.update", "DynDNS", "DynDNS-Update", state: .ok,
                                    desired: "Hostname zeigt auf die aktuelle öffentliche IP",
                                    actual: "\(status.hostname) → \(ip) aktualisiert"))
                }
            } else {
                let message = status.message?.isEmpty == false ? status.message! : "unbekannter Fehler"
                out.append(make("dyndns.update", "DynDNS", "DynDNS-Update", state: .error,
                                desired: "Hostname zeigt auf die aktuelle öffentliche IP",
                                actual: "fehlgeschlagen: \(message)",
                                hint: "Update-URL, Benutzername/Passwort und Hostname prüfen."))
            }
        } else {
            out.append(make("dyndns.update", "DynDNS", "DynDNS-Update", state: .info,
                            desired: "Hostname zeigt auf die aktuelle öffentliche IP",
                            actual: "noch nicht aktualisiert",
                            hint: "Wird nach der nächsten Ermittlung der öffentlichen IP aktualisiert."))
        }
        return out
    }

    // MARK: - OpenCode

    /// Observes the OpenCode background service (`opencode serve --service`) of the
    /// configured API owner. Monitoring only – OpenCode installs and manages the service itself.
    private func opencodeChecks(
        state: DesiredState,
        t: SystemToolkit,
        runner: CommandRunning,
        now: Date
    ) -> [CheckResult] {
        var out: [CheckResult] = []
        let home = paths.userHomeDirectory
        let label = OpenCode.serviceLabel
        let uid = Int(paths.stateOwnerUID)

        // LaunchAgent definition.
        let plistURL = OpenCode.launchAgentURL(home: home)
        if FileManager.default.fileExists(atPath: plistURL.path) {
            out.append(make("opencode.launchagent", "OpenCode", "LaunchAgent", feature: .opencode, state: .ok,
                            desired: "\(label).plist vorhanden", actual: plistURL.path))
        } else {
            out.append(make("opencode.launchagent", "OpenCode", "LaunchAgent", feature: .opencode, state: .error,
                            desired: "\(label).plist vorhanden", actual: "Datei fehlt",
                            hint: "Als Benutzer (UID \(uid)) `opencode service start` ausführen; OpenCode legt den LaunchAgent an."))
        }

        // launchd state of the user agent.
        let service = t.launchdUserService(uid: uid, label: label)
        if service.running {
            out.append(make("opencode.service", "OpenCode", "Dienst", feature: .opencode, state: .ok,
                            desired: "\(label) läuft (launchd)", actual: "läuft (launchd)"))
        } else if service.loaded {
            out.append(make("opencode.service", "OpenCode", "Dienst", feature: .opencode, state: .error,
                            desired: "\(label) läuft (launchd)", actual: "geladen, aber nicht aktiv",
                            hint: "Im Terminal `opencode service restart` ausführen."))
        } else {
            out.append(make("opencode.service", "OpenCode", "Dienst", feature: .opencode, state: .error,
                            desired: "\(label) läuft (launchd)", actual: "nicht geladen",
                            hint: "Im Terminal `opencode service start` ausführen."))
        }

        // Server process.
        if let pid = t.opencodeProcessID(uid: uid) {
            out.append(make("opencode.process", "OpenCode", "Server-Prozess", feature: .opencode, state: .ok,
                            desired: "\(OpenCode.processPattern) läuft", actual: "läuft (PID \(pid))"))
        } else {
            out.append(make("opencode.process", "OpenCode", "Server-Prozess", feature: .opencode, state: .error,
                            desired: "\(OpenCode.processPattern) läuft", actual: "kein Prozess gefunden",
                            hint: "Im Terminal `opencode service start` ausführen."))
        }

        // Default port (documented; OpenCode's config file is not read).
        let port = OpenCode.defaultPort
        let listening = t.portListening(port)
        if listening == true {
            out.append(make("opencode.port", "OpenCode", "Port", feature: .opencode, state: .ok,
                            desired: "TCP \(port) lauscht (Standardport)", actual: "TCP \(port) lauscht"))
        } else if listening == nil {
            out.append(make("opencode.port", "OpenCode", "Port", feature: .opencode, state: .info,
                            desired: "TCP \(port) lauscht (Standardport)", actual: "nicht prüfbar",
                            hint: "Wird vom Hintergrunddienst geprüft."))
        } else {
            out.append(make("opencode.port", "OpenCode", "Port", feature: .opencode, state: .error,
                            desired: "TCP \(port) lauscht (Standardport)", actual: "TCP \(port) lauscht nicht",
                            hint: "Standardport des OpenCode-Dienstes laut Doku (macOS). Mit `opencode service status` prüfen; ein abweichend konfigurierter Port wird nicht geprüft."))
        }

        if state.features.opencode {
            out.append(openCodeVersionCheck(runner: runner, now: now))
        } else {
            // Do not start a network probe for a disabled feature.
            out.append(make("opencode.version", "OpenCode", "Version", feature: .opencode, state: .disabled,
                            desired: "Installierte und aktuelle Version vergleichen", actual: "Feature ist aus"))
        }

        if !state.features.opencode {
            return out.map { disabledCopy($0, feature: .opencode) }
        }
        return out
    }

    private func openCodeVersionCheck(runner: CommandRunning, now: Date) -> CheckResult {
        let status = openCodeVersionCache.status(runner: runner, now: now)
        let desired = "Installierte und aktuelle Version vergleichen"
        switch status {
        case .checked(let installed, let latest):
            let updateAvailable = installed < latest
            return make("opencode.version", "OpenCode", "Version", feature: .opencode,
                        state: updateAvailable ? .warning : .info,
                        desired: desired,
                        actual: "installiert \(installed.description), online \(latest.description)",
                        hint: updateAvailable ? "OpenCode auf Version \(latest.description) aktualisieren." : nil)
        case .failed(let message):
            return make("opencode.version", "OpenCode", "Version", feature: .opencode, state: .error,
                        desired: desired, actual: message,
                        hint: "Mit `opencode --version` und der Internetverbindung prüfen.")
        }
    }

    // MARK: - macOS settings

    private func macChecks(state: DesiredState, t: SystemToolkit) -> [CheckResult] {
        var out: [CheckResult] = []
        let anyFeature = state.features.anyEnabled

        if let values = t.pmsetValues() {
            if state.pureServerMode, let sleep = values["sleep"] {
                if sleep == 0 {
                    out.append(make("macos.sleep", "macOS", "Ruhezustand", state: .ok,
                                    desired: "sleep 0 (Rechner schläft nie)", actual: "sleep 0", canFix: true))
                } else {
                    out.append(make("macos.sleep", "macOS", "Ruhezustand", state: .error,
                                    desired: "sleep 0 (Rechner schläft nie)", actual: "sleep \(sleep) min",
                                    hint: "Rechner würde einfrieren und Remote-Zugang verlieren.", canFix: true))
                }
            }
            if let value = values["autorestart"] {
                if value == 1 {
                    out.append(make("macos.autorestart", "macOS", "Neustart nach Stromausfall", state: .ok,
                                    desired: "autorestart 1", actual: "autorestart 1", canFix: true))
                } else {
                    out.append(make("macos.autorestart", "macOS", "Neustart nach Stromausfall", state: .warning,
                                    desired: "autorestart 1", actual: "autorestart \(value)",
                                    hint: "Nach Stromausfall startet der Mac nicht von selbst.", canFix: true))
                }
            }
            if let value = values["womp"] {
                if value == 1 {
                    out.append(make("macos.womp", "macOS", "Wake on LAN", state: .ok,
                                    desired: "womp 1", actual: "womp 1", canFix: true))
                } else {
                    out.append(make("macos.womp", "macOS", "Wake on LAN", state: .info,
                                    desired: "womp 1", actual: "womp \(value)", canFix: true))
                }
            }
        } else if state.pureServerMode {
            out.append(make("macos.sleep", "macOS", "Energieeinstellungen", state: .info,
                            desired: "sleep 0, autorestart 1, womp 1", actual: "pmset nicht lesbar"))
        }

        if let firewall = t.firewallEnabled() {
            if firewall {
                out.append(make("macos.firewall", "macOS", "Firewall", state: .ok,
                                desired: "aktiv", actual: "aktiv", canFix: true))
            } else {
                out.append(make("macos.firewall", "macOS", "Firewall", state: .warning,
                                desired: "aktiv", actual: "aus",
                                hint: "Wird beim Einrichten eingeschaltet; sshd und Bildschirmfreigabe werden zugelassen.", canFix: true))
            }
        } else {
            out.append(make("macos.firewall", "macOS", "Firewall", state: .info,
                            desired: "aktiv", actual: "nicht prüfbar"))
        }

        if state.pureServerMode, let vault = t.fileVaultEnabled() {
            if vault {
                out.append(make("macos.filevault", "macOS", "FileVault", state: .warning,
                                desired: "aus (für unbeaufsichtigten Neustart)", actual: "an",
                                hint: "Nach einem Neustart ist eine lokale Anmeldung zum Entsperren nötig; Remote-Zugang startet erst danach."))
            } else {
                out.append(make("macos.filevault", "macOS", "FileVault", state: .ok,
                                desired: "aus (für unbeaufsichtigten Neustart)", actual: "aus"))
            }
        }

        if let updates = t.automaticUpdates() {
            if updates.installMacOS && updates.critical {
                out.append(make("macos.updates", "macOS", "Automatische Updates", state: .ok,
                                desired: "Sicherheits- und macOS-Updates automatisch", actual: "aktiv"))
            } else {
                var off: [String] = []
                if !updates.installMacOS { off.append("macOS-Updates") }
                if !updates.critical { off.append("Sicherheitsupdates") }
                out.append(make("macos.updates", "macOS", "Automatische Updates", state: .info,
                                desired: "Sicherheits- und macOS-Updates automatisch",
                                actual: "nicht aktiv: \(off.joined(separator: ", "))",
                                hint: "Systemeinstellungen → Allgemein → Softwareupdate."))
            }
        } else {
            out.append(make("macos.updates", "macOS", "Automatische Updates", state: .info,
                            desired: "Sicherheits- und macOS-Updates automatisch", actual: "nicht konfiguriert",
                            hint: "Systemeinstellungen → Allgemein → Softwareupdate."))
        }

        if !anyFeature {
            out = out.map { disabledCopy($0, feature: nil) }
        }
        return out
    }

    // MARK: - Conflicts with other remote access installations

    private func conflictChecks(
        state: DesiredState,
        t: SystemToolkit,
        runtime: WireGuardRuntime?,
        isRoot: Bool
    ) -> [CheckResult] {
        _ = isRoot
        var out: [CheckResult] = []

        let foreignServices = t.foreignWireGuardServiceLabels()
        if foreignServices.isEmpty {
            out.append(make("system.conflict.services", "System", "Fremde WireGuard-Dienste", feature: .wireguard, state: .ok,
                            desired: "kein fremder WireGuard-Manager", actual: "keine gefunden"))
        } else {
            out.append(make("system.conflict.services", "System", "Fremde WireGuard-Dienste", feature: .wireguard, state: .warning,
                            desired: "kein fremder WireGuard-Manager", actual: foreignServices.joined(separator: ", "),
                            hint: "Fremde WireGuard-Dienste können dasselbe Tunnelnetz verwalten. Sie werden nicht automatisch entfernt."))
        }

        let ourInterface = runtime?.interface
        let foreignSockets = t.wireguardSocketInterfaces().filter { $0 != ourInterface }
        let processCount = t.wireguardGoProcessCount() ?? 0
        let expectedProcesses = ourInterface == nil ? 0 : 1
        if !foreignSockets.isEmpty || processCount > expectedProcesses {
            var parts: [String] = []
            if !foreignSockets.isEmpty { parts.append("Sockets: \(foreignSockets.joined(separator: ", "))") }
            if processCount > expectedProcesses { parts.append("\(processCount) wireguard-go-Prozesse") }
            out.append(make("system.conflict.wireguard", "System", "Fremde WireGuard-Interfaces", feature: .wireguard, state: .warning,
                            desired: "nur ein WireGuard-Manager", actual: parts.joined(separator: "; "),
                            hint: "Nur ein Prozess darf das Tunnelnetz verwalten. Fremde Interfaces werden nicht automatisch beendet."))
        } else {
            out.append(make("system.conflict.wireguard", "System", "Fremde WireGuard-Interfaces", feature: .wireguard, state: .ok,
                            desired: "nur ein WireGuard-Manager", actual: "keine fremden Interfaces"))
        }

        if !state.features.wireguard {
            return out.map { disabledCopy($0, feature: .wireguard) }
        }
        return out
    }
}

/// POSIX errno for a path (0 when it can be stat'ed). Used to tell permission
/// problems apart from a missing file, which NSError bridges ambiguously.
private func pathErrno(_ path: String) -> Int32 {
    var info = stat()
    return stat(path, &info) == 0 ? 0 : errno
}

public extension CheckEvaluator {
    /// Applies only the desired side of a feature change. Actual check states
    /// are deliberately left untouched so they can arrive asynchronously.
    static func desiredFeatureState(
        checks: [CheckResult],
        feature: Feature,
        enabled: Bool
    ) -> [CheckResult] {
        checks.map { check in
            guard check.feature == feature else { return check }
            var desired = check
            if feature == .ssh && check.id == "ssh.service" {
                desired.desired = enabled ? "aktiv, Port 22 lauscht" : "deaktiviert, Port 22 geschlossen"
            } else if feature == .vnc && check.id == "vnc.service" {
                desired.desired = enabled ? "Dienst aktiviert" : "deaktiviert"
            } else if feature == .vnc && check.id == "vnc.listen" {
                desired.desired = enabled ? "Port 5900 lauscht" : "Port 5900 geschlossen"
            }
            return desired
        }
    }

    /// Previews only the desired state while a feature change is being saved.
    /// The previous actual state, actual text, hints, and repair flags remain
    /// untouched until the daemon publishes a fresh snapshot.
    static func previewFeatureState(
        checks: [CheckResult],
        feature: Feature,
        enabled: Bool
    ) -> [CheckResult] {
        desiredFeatureState(checks: checks, feature: feature, enabled: enabled)
    }
}
