import Foundation

public struct ReconcileOutcome: Sendable {
    public var changes: [String] = []
    public var errors: [String] = []

    public init(changes: [String] = [], errors: [String] = []) {
        self.changes = changes
        self.errors = errors
    }

    public var isEmpty: Bool { changes.isEmpty && errors.isEmpty }

    public mutating func merge(_ other: ReconcileOutcome) {
        changes += other.changes
        errors += other.errors
    }
}

/// Applies all automatically manageable parts of the desired state.
/// Idempotent: only differences from the current system cause actions.
public struct Reconciler: Sendable {
    public let paths: RothwirePaths
    public let tools: ToolPaths

    public init(paths: RothwirePaths, tools: ToolPaths? = nil) {
        self.paths = paths
        self.tools = tools ?? ToolPaths(directory: paths.toolsDirectory)
    }

    public func reconcile(state: DesiredState, runner: CommandRunning) -> ReconcileOutcome {
        let toolkit = SystemToolkit(runner: runner, paths: paths, tools: tools)
        var outcome = ReconcileOutcome()
        outcome.merge(reconcileSSH(state: state, t: toolkit, runner: runner))
        outcome.merge(reconcileVNC(state: state, t: toolkit, runner: runner))
        outcome.merge(reconcileSystem(state: state, t: toolkit, runner: runner))
        return outcome
    }

    // MARK: - SSH

    private func reconcileSSH(state: DesiredState, t: SystemToolkit, runner: CommandRunning) -> ReconcileOutcome {
        var out = ReconcileOutcome()
        let users = state.users
        if state.features.ssh {
            let wanted = SystemToolkit.renderSSHDDropIn(users: users)
            let dropInChanged = writeManagedFile(
                at: paths.sshDropInURL,
                content: wanted,
                mode: 0o644,
                rootOwned: geteuid() == 0
            )
            if dropInChanged {
                out.changes.append("SSH-Drop-in geschrieben")
            }
            let effective = t.sshdEffectiveConfig()
            let needsReload: Bool
            if effective.ok {
                needsReload = dropInChanged || !SystemToolkit.sshdMismatches(values: effective.values, users: users).isEmpty
            } else {
                needsReload = dropInChanged
            }
            if needsReload && reloadSSHD(runner: runner) {
                out.changes.append("sshd neu geladen")
            }
            let disabled = t.isServiceDisabled("com.openssh.sshd")
            let listening = t.portListening(22) ?? false
            if disabled || !listening {
                enableSSH(t: t, runner: runner, out: &out)
            }
        } else {
            if FileManager.default.fileExists(atPath: paths.sshDropInURL.path) {
                do {
                    try FileManager.default.removeItem(at: paths.sshDropInURL)
                    out.changes.append("SSH-Drop-in entfernt")
                    if reloadSSHD(runner: runner) {
                        out.changes.append("sshd neu geladen")
                    }
                } catch {
                    out.errors.append("SSH-Drop-in konnte nicht entfernt werden: \(error.localizedDescription)")
                }
            }
            let disabled = t.isServiceDisabled("com.openssh.sshd")
            let listening = t.portListening(22) ?? false
            if !disabled || listening {
                disableSSH(t: t, runner: runner, out: &out)
            }
        }
        return out
    }

    private func enableSSH(t: SystemToolkit, runner: CommandRunning, out: inout ReconcileOutcome) {
        _ = runner.run("/bin/launchctl", ["enable", "system/com.openssh.sshd"], timeout: 5)
        _ = runner.run("/bin/launchctl", ["bootstrap", "system", "/System/Library/LaunchDaemons/ssh.plist"], timeout: 5)
        _ = runner.run("/bin/launchctl", ["kickstart", "system/com.openssh.sshd"], timeout: 5)
        usleep(300_000)
        if t.portListening(22) == true {
            out.changes.append("Remote Login aktiviert")
            return
        }
        // Fallback: official toggle (needs Full Disk Access for the daemon on newer macOS).
        let fallback = runner.run("/usr/sbin/systemsetup", ["-setremotelogin", "on"], timeout: 15)
        usleep(500_000)
        if t.portListening(22) == true {
            out.changes.append("Remote Login aktiviert (systemsetup)")
        } else {
            let detail = fallback.combinedOutput.isEmpty ? "" : " (\(fallback.combinedOutput))"
            out.errors.append("Remote Login konnte nicht aktiviert werden. Ggf. dem Hintergrunddienst unter Datenschutz → Festplattenvollzugriff erlauben oder in den Systemeinstellungen einschalten.\(detail)")
        }
    }

    private func disableSSH(t: SystemToolkit, runner: CommandRunning, out: inout ReconcileOutcome) {
        _ = runner.run("/usr/sbin/systemsetup", ["-setremotelogin", "off"], timeout: 15)
        _ = runner.run("/bin/launchctl", ["disable", "system/com.openssh.sshd"], timeout: 5)
        _ = runner.run("/bin/launchctl", ["bootout", "system/com.openssh.sshd"], timeout: 5)
        usleep(300_000)
        if t.portListening(22) == true {
            out.errors.append("Remote Login ließ sich nicht deaktivieren. Ggf. in den Systemeinstellungen ausschalten.")
        } else {
            out.changes.append("Remote Login deaktiviert")
        }
    }

    /// Sends SIGHUP to the launchd-managed sshd listener; existing sessions stay alive.
    private func reloadSSHD(runner: CommandRunning) -> Bool {
        let ps = runner.run("/bin/ps", ["-axo", "pid=,command="], timeout: 5)
        guard ps.ok else { return false }
        var reloaded = false
        for line in ps.stdout.split(separator: "\n") {
            let text = String(line)
            guard text.contains("/usr/sbin/sshd -D"), text.contains("[listener]"), !text.contains("sshd_config_wireguard") else {
                continue
            }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard let pidString = trimmed.split(separator: " ").first, Int(pidString) != nil else { continue }
            let result = runner.run("/bin/kill", ["-HUP", String(pidString)], timeout: 3)
            if result.ok { reloaded = true }
        }
        return reloaded
    }

    // MARK: - VNC

    private func reconcileVNC(state: DesiredState, t: SystemToolkit, runner: CommandRunning) -> ReconcileOutcome {
        var out = ReconcileOutcome()
        if state.features.vnc {
            let disabled = t.isServiceDisabled("com.apple.screensharing")
            let listening = t.portListening(5900) ?? false
            if disabled || !listening {
                _ = runner.run("/bin/launchctl", ["enable", "system/com.apple.screensharing"], timeout: 5)
                _ = runner.run("/bin/launchctl", ["bootstrap", "system", "/System/Library/LaunchDaemons/com.apple.screensharing.plist"], timeout: 5)
                usleep(400_000)
                if t.portListening(5900) == true {
                    out.changes.append("Bildschirmfreigabe aktiviert")
                } else {
                    out.errors.append("Bildschirmfreigabe konnte nicht gestartet werden. Ggf. in den Systemeinstellungen → Allgemein → Freigaben einschalten.")
                }
            }
            let group = SystemToolkit.screenSharingACLGroup
            let status = t.screenSharingACLGroupStatus()
            if status.exists == nil {
                out.errors.append("Bildschirmfreigabe-ACL konnte nicht geprüft werden: \(status.error ?? "unbekannter Fehler")")
                return out
            }
            if status.exists == false {
                let result = runner.run(
                    "/usr/sbin/dseditgroup",
                    ["-o", "create", "-t", "group", group],
                    timeout: 10
                )
                if result.ok {
                    out.changes.append("Bildschirmfreigabe-ACL-Gruppe erstellt")
                } else {
                    out.errors.append("Bildschirmfreigabe-ACL-Gruppe konnte nicht erstellt werden: \(result.combinedOutput)")
                    return out
                }
            }
            guard let members = t.screenSharingACLMembers() else {
                out.errors.append("Bildschirmfreigabe-ACL-Mitglieder konnten nicht gelesen werden")
                return out
            }
            let desired = Set(state.users)
            let current = Set(members)
            for user in state.users where !current.contains(user) {
                let result = runner.run(
                    "/usr/sbin/dseditgroup",
                    ["-o", "edit", "-a", user, "-t", "user", group],
                    timeout: 10
                )
                if result.ok {
                    out.changes.append("Bildschirmfreigabe-Zugriff für \(user) ergänzt")
                } else {
                    out.errors.append("Bildschirmfreigabe-Zugriff für \(user) konnte nicht ergänzt werden: \(result.combinedOutput)")
                }
            }
            for member in members where !desired.contains(member) {
                let result = runner.run(
                    "/usr/sbin/dseditgroup",
                    ["-o", "delete", "-t", "user", member, group],
                    timeout: 10
                )
                if result.ok {
                    out.changes.append("Bildschirmfreigabe-Zugriff für \(member) entfernt")
                } else {
                    out.errors.append("Bildschirmfreigabe-Zugriff für \(member) konnte nicht entfernt werden: \(result.combinedOutput)")
                }
            }
        } else {
            let disabled = t.isServiceDisabled("com.apple.screensharing")
            let listening = t.portListening(5900) ?? false
            if !disabled || listening {
                _ = runner.run("/bin/launchctl", ["disable", "system/com.apple.screensharing"], timeout: 5)
                _ = runner.run("/bin/launchctl", ["bootout", "system/com.apple.screensharing"], timeout: 5)
                usleep(300_000)
                if t.portListening(5900) == true {
                    out.errors.append("Bildschirmfreigabe ließ sich nicht deaktivieren. Ggf. in den Systemeinstellungen ausschalten.")
                } else {
                    out.changes.append("Bildschirmfreigabe deaktiviert")
                }
            }
        }
        return out
    }

    // MARK: - Energy and firewall

    private func reconcileSystem(state: DesiredState, t: SystemToolkit, runner: CommandRunning) -> ReconcileOutcome {
        var out = ReconcileOutcome()
        guard state.features.anyEnabled else { return out }

        if let values = t.pmsetValues() {
            var args: [String] = []
            if state.pureServerMode && values["sleep"] != 0 { args += ["sleep", "0"] }
            if values["autorestart"] != 1 { args += ["autorestart", "1"] }
            if values["womp"] != 1 { args += ["womp", "1"] }
            if !args.isEmpty {
                let r = runner.run("/usr/bin/pmset", ["-a"] + args, timeout: 10)
                if r.ok {
                    out.changes.append("Energieeinstellungen angepasst: \(args.joined(separator: " "))")
                } else {
                    out.errors.append("pmset fehlgeschlagen: \(r.combinedOutput)")
                }
            }
        } else {
            out.errors.append("Energieeinstellungen nicht lesbar (pmset -g custom)")
        }

        if t.firewallEnabled() == false {
            let r = runner.run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--setglobalstate", "on"], timeout: 10)
            if r.ok {
                out.changes.append("Firewall eingeschaltet")
                for app in ["/usr/libexec/sshd-keygen-wrapper", "/usr/sbin/sshd"] where FileManager.default.fileExists(atPath: app) {
                    _ = runner.run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--add", app], timeout: 10)
                    _ = runner.run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--unblockapp", app], timeout: 10)
                }
            } else {
                out.errors.append("Firewall konnte nicht eingeschaltet werden: \(r.combinedOutput)")
            }
        }
        return out
    }

    // MARK: - Managed files

    /// Writes `content` atomically if it differs from the file on disk.
    /// Returns `true` when the file was created or changed.
    @discardableResult
    public func writeManagedFile(at url: URL, content: String, mode: Int, rootOwned: Bool) -> Bool {
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) {
            try? fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        }
        let data = Data(content.utf8)
        if let existing = fm.contents(atPath: url.path),
           existing == data,
           let attrs = try? fm.attributesOfItem(atPath: url.path),
           ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777 == mode {
            return false
        }
        let temp = parent.appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        do {
            try data.write(to: temp, options: [.atomic])
            try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: temp.path)
            if rootOwned {
                try? fm.setAttributes([.ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: temp.path)
            }
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: url)
            }
            try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            return true
        } catch {
            try? fm.removeItem(at: temp)
            return false
        }
    }
}
