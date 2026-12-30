import Foundation

/// Read-only helpers around macOS system commands, shared by checks and the
/// reconciler. Everything goes through `CommandRunning`, so tests can fake it.
public struct SystemToolkit: Sendable {
    public let runner: CommandRunning
    public let paths: RothwirePaths
    public let tools: ToolPaths

    public init(runner: CommandRunning, paths: RothwirePaths, tools: ToolPaths) {
        self.runner = runner
        self.paths = paths
        self.tools = tools
    }

    // MARK: - launchd

    /// Parses `launchctl print-disabled system` into `label -> disabled`.
    public func serviceDisabledOverrides() -> [String: Bool]? {
        let r = runner.run("/bin/launchctl", ["print-disabled", "system"], timeout: 5)
        guard r.ok else { return nil }
        var result: [String: Bool] = [:]
        for line in r.stdout.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("\""), let arrow = text.range(of: "=>") else { continue }
            let labelPart = text[text.index(after: text.startIndex)..<arrow.lowerBound]
            let label = labelPart.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            let value = text[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
            switch value {
            case "disabled", "true":
                result[label] = true
            case "enabled", "false":
                result[label] = false
            default:
                continue
            }
        }
        return result
    }

    /// `true` only when launchd explicitly disables the service.
    public func isServiceDisabled(_ label: String) -> Bool {
        guard let overrides = serviceDisabledOverrides() else { return false }
        return overrides[label] ?? false
    }

    public func isServiceLoaded(_ label: String) -> Bool {
        runner.run("/bin/launchctl", ["print", "system/\(label)"], timeout: 5).ok
    }

    /// Loaded launchd jobs whose label mentions WireGuard and that do not
    /// belong to Rothwire Server (e.g. leftovers of earlier tools). Works for
    /// root (system domain); unprivileged callers see fewer jobs.
    public func foreignWireGuardServiceLabels() -> [String] {
        let ownLabel = "dev.r0the.rothwire.serverd"
        let r = runner.run("/bin/launchctl", ["list"], timeout: 5)
        guard r.ok else { return [] }
        var labels: [String] = []
        for line in r.stdout.split(separator: "\n").dropFirst() {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 3 else { continue }
            let label = parts[2]
            if label == ownLabel { continue }
            if label.lowercased().contains("wireguard") { labels.append(label) }
        }
        return labels.sorted()
    }

    // MARK: - Processes and ports

    public func processRunning(_ name: String) -> Bool {
        runner.run("/usr/bin/pgrep", ["-x", name], timeout: 3).ok
    }

    /// Local TCP/UDP ports from `lsof`. `netstat` is not used: on recent macOS
    /// its inet section can be missing entirely when started from an
    /// ad-hoc-signed binary, and `netstat -p tcp` returns nothing. `lsof` is
    /// reliable for root; unprivileged callers only see their own sockets
    /// (checks fall back to a TCP connect probe for 22 and 5900).
    public func listeningPorts(proto: String) -> Set<Int>? {
        let args = proto == "tcp" ? ["-nP", "-iTCP", "-sTCP:LISTEN"] : ["-nP", "-iUDP"]
        let r = runner.run("/usr/sbin/lsof", args, timeout: 5)
        guard r.ok else { return nil }
        var ports = Set<Int>()
        for line in r.stdout.split(separator: "\n").dropFirst() {
            let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let typeIndex = cols.firstIndex(where: { $0 == "TCP" || $0 == "UDP" }),
                  typeIndex + 1 < cols.count else { continue }
            let name = cols[typeIndex + 1]
            if proto == "tcp" {
                guard cols[(typeIndex + 1)...].contains("(LISTEN)") else { continue }
            }
            guard !name.contains("->"), let colon = name.lastIndex(of: ":") else { continue }
            if let port = Int(name[name.index(after: colon)...]) {
                ports.insert(port)
            }
        }
        return ports
    }

    public func portListening(_ port: Int, proto: String = "tcp") -> Bool? {
        guard let ports = listeningPorts(proto: proto) else { return nil }
        return ports.contains(port)
    }

    /// TCP connect probe against a local address (via `nc -z`). Used only as a
    /// fallback for unprivileged checks, where `lsof` cannot see root-owned
    /// sockets (sshd, launchd's Screen Sharing listener).
    public func tcpConnectProbe(_ port: Int, host: String = "127.0.0.1") -> Bool {
        runner.run("/usr/bin/nc", ["-z", "-G", "1", host, String(port)], timeout: 3).ok
    }

    // MARK: - SSH

    public static func renderSSHDDropIn(users: [String]) -> String {
        var lines = [
            "# Managed by Rothwire Server. Changes will be overwritten.",
            "PasswordAuthentication no",
            "KbdInteractiveAuthentication no",
            "PubkeyAuthentication yes",
            "PermitRootLogin no",
        ]
        if users.isEmpty {
            // Fail closed if an invalid state reaches the reconciler directly.
            lines.append("DenyUsers *")
        } else {
            lines.append("AllowUsers \(users.joined(separator: " "))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public func sshConfigIncludesDropIn() -> Bool? {
        guard let text = try? String(contentsOf: paths.sshMainConfigURL, encoding: .utf8) else {
            return nil
        }
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") { continue }
            let lower = trimmed.lowercased()
            if lower.hasPrefix("include ") && lower.contains("sshd_config.d") {
                return true
            }
        }
        return false
    }

    /// Effective configuration from `sshd -T`.
    public func sshdEffectiveConfig() -> (ok: Bool, values: [String: String], error: String?) {
        let r = runner.run("/usr/sbin/sshd", ["-T", "-f", paths.sshMainConfigURL.path], timeout: 5)
        guard r.ok else {
            return (false, [:], r.combinedOutput)
        }
        var values: [String: String] = [:]
        for line in r.stdout.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard let key = parts.first?.lowercased() else { continue }
            let value = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            // sshd -T prints one line per user for list options such as AllowUsers.
            if key == "allowusers", let existing = values[key], !existing.isEmpty {
                values[key] = existing + " " + value
            } else {
                values[key] = value
            }
        }
        return (true, values, nil)
    }

    /// Compares effective `sshd -T` values with the desired key-only setup.
    public static func sshdMismatches(values: [String: String], users: [String]) -> [String] {
        var wrong: [String] = []
        if values["passwordauthentication"] != "no" {
            wrong.append("PasswordAuthentication \(values["passwordauthentication"] ?? "?")")
        }
        if values["kbdinteractiveauthentication"] != "no" {
            wrong.append("KbdInteractiveAuthentication \(values["kbdinteractiveauthentication"] ?? "?")")
        }
        if values["pubkeyauthentication"] != "yes" {
            wrong.append("PubkeyAuthentication \(values["pubkeyauthentication"] ?? "?")")
        }
        if values["permitrootlogin"] != "no" {
            wrong.append("PermitRootLogin \(values["permitrootlogin"] ?? "?")")
        }
        let allow = (values["allowusers"] ?? "").split(separator: " ").map(String.init)
        if users.isEmpty {
            if values["denyusers"]?.contains("*") != true {
                wrong.append("DenyUsers *")
            }
        } else if Set(allow) != Set(users) {
            wrong.append("AllowUsers \(values["allowusers"] ?? "(nicht gesetzt)")")
        }
        return wrong
    }

    // MARK: - Users and Screen Sharing ACL

    public func homeDirectory(of user: String) -> String? {
        let r = runner.run("/usr/bin/dscl", [".", "-read", "/Users/\(user)", "NFSHomeDirectory"], timeout: 5)
        guard r.ok else { return nil }
        guard let range = r.stdout.range(of: "NFSHomeDirectory:") else { return nil }
        let path = r.stdout[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    public func userID(of user: String) -> Int? {
        let r = runner.run("/usr/bin/id", ["-u", user], timeout: 3)
        guard r.ok else { return nil }
        return Int(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func user(_ user: String, isInGroup group: String) -> Bool {
        let r = runner.run("/usr/bin/id", ["-Gn", user], timeout: 3)
        guard r.ok else { return false }
        let groups = r.stdout.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        return groups.contains(group)
    }

    public static let screenSharingACLGroup = "com.apple.access_screensharing"

    /// macOS creates this group only when Screen Sharing is limited to specific users.
    public func screenSharingACLGroupStatus() -> (exists: Bool?, error: String?) {
        let result = runner.run(
            "/usr/bin/dscl",
            [".", "-read", "/Groups/\(SystemToolkit.screenSharingACLGroup)", "RecordName"],
            timeout: 5
        )
        if result.ok { return (true, nil) }
        let output = result.combinedOutput.lowercased()
        if result.exitCode == 1 && (output.contains("not found") || output.contains("does not exist") || output.contains("unable to find")) {
            return (false, nil)
        }
        return (nil, result.combinedOutput)
    }

    public func screenSharingACLGroupExists() -> Bool {
        screenSharingACLGroupStatus().exists == true
    }

    /// Returns the current local group membership, or nil when it cannot be read.
    public func screenSharingACLMembers() -> [String]? {
        let result = runner.run(
            "/usr/bin/dscl",
            [".", "-read", "/Groups/\(SystemToolkit.screenSharingACLGroup)", "GroupMembership"],
            timeout: 5
        )
        guard result.ok, let range = result.stdout.range(of: "GroupMembership:") else { return nil }
        let rest = result.stdout[range.upperBound...]
        return rest.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
    }

    // MARK: - Energy and security settings

    /// Values from `pmset -g custom` (later sections override earlier ones for the same key).
    public func pmsetValues() -> [String: Int]? {
        let r = runner.run("/usr/bin/pmset", ["-g", "custom"], timeout: 5)
        guard r.ok else { return nil }
        var values: [String: Int] = [:]
        for line in r.stdout.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 2, let value = Int(parts[1]) else { continue }
            values[parts[0]] = value
        }
        return values.isEmpty ? nil : values
    }

    public func firewallEnabled() -> Bool? {
        let r = runner.run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], timeout: 5)
        guard r.ok else { return nil }
        guard let range = r.stdout.range(of: "State = ") else { return nil }
        let rest = r.stdout[range.upperBound...]
        let digits = rest.prefix { $0.isNumber }
        guard let state = Int(digits) else { return nil }
        return state != 0
    }

    public func fileVaultEnabled() -> Bool? {
        let r = runner.run("/usr/bin/fdesetup", ["status"], timeout: 5)
        guard r.ok else { return nil }
        if r.stdout.contains("FileVault is On") { return true }
        if r.stdout.contains("FileVault is Off") { return false }
        return nil
    }

    public func automaticUpdates() -> (installMacOS: Bool, critical: Bool)? {
        let r = runner.run("/usr/bin/defaults", ["export", "/Library/Preferences/com.apple.SoftwareUpdate", "-"], timeout: 5)
        guard r.ok, let data = r.stdout.data(using: .utf8) else { return nil }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dict = plist as? [String: Any] else { return nil }
        return (boolValue(dict["AutomaticallyInstallMacOSUpdates"]), boolValue(dict["CriticalUpdateInstall"]))
    }

    private func boolValue(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.intValue != 0 }
        if let s = value as? String { return s == "1" || s.lowercased() == "true" }
        return false
    }

    // MARK: - Displays

    public func displayCount() -> Int? {
        let r = runner.run("/usr/sbin/system_profiler", ["SPDisplaysDataType"], timeout: 20)
        guard r.ok else { return nil }
        return r.stdout.components(separatedBy: "Resolution").count - 1
    }

    // MARK: - WireGuard / processes

    public func wireguardGoProcessCount() -> Int? {
        let r = runner.run("/bin/ps", ["-axo", "pid=,command="], timeout: 5)
        guard r.ok else { return nil }
        return r.stdout.split(separator: "\n").filter { $0.contains("wireguard-go") && !$0.contains("grep") }.count
    }

    /// Socket files in `/var/run/wireguard` (one per userspace interface).
    public func wireguardSocketInterfaces() -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: paths.runDirectory.path) else {
            return []
        }
        return names
            .filter { $0.hasSuffix(".sock") }
            .map { String($0.dropLast(".sock".count)) }
            .sorted()
    }

    /// Owner uid of a file (used to find the user's launchd domain).
    public func fileOwnerID(atPath path: String) -> Int? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let owner = attrs[.ownerAccountID] as? NSNumber else { return nil }
        return owner.intValue
    }

    /// State of a per-user launchd agent (`launchctl print gui/<uid>/<label>`).
    public func launchdUserService(uid: Int, label: String) -> (loaded: Bool, running: Bool) {
        let result = runner.run("/bin/launchctl", ["print", "gui/\(uid)/\(label)"], timeout: 5)
        guard result.ok else { return (false, false) }
        return (true, result.stdout.contains("state = running"))
    }

    /// PID of the OpenCode background server running as `uid`, if any.
    public func opencodeProcessID(uid: Int) -> Int? {
        let result = runner.run("/usr/bin/pgrep", ["-u", String(uid), "-f", OpenCode.processPattern], timeout: 3)
        guard result.ok else { return nil }
        let first = result.stdout.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return Int(first)
    }

    public func interfaceHasAddress(_ interface: String, ip: String) -> Bool? {
        let r = runner.run("/sbin/ifconfig", [interface], timeout: 3)
        guard r.ok else { return false }
        let tokens = r.stdout.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init)
        for (index, token) in tokens.enumerated() where token == "inet" && index + 1 < tokens.count {
            let address = tokens[index + 1].split(separator: "/").first.map(String.init) ?? tokens[index + 1]
            if address == ip { return true }
        }
        return false
    }
}

public func formatBytes(_ value: UInt64) -> String {
    if value < 1024 { return "\(value) B" }
    let units = ["KB", "MB", "GB", "TB"]
    var number = Double(value) / 1024.0
    var index = 0
    while number >= 1024 && index < units.count - 1 {
        number /= 1024.0
        index += 1
    }
    return String(format: "%.1f %@", number, units[index])
}

public func formatDuration(_ interval: TimeInterval) -> String {
    let seconds = max(0, Int(interval))
    if seconds < 60 { return "\(seconds) s" }
    if seconds < 3600 { return "\(seconds / 60) min" }
    if seconds < 86400 { return "\(seconds / 3600) h \(seconds % 3600 / 60) min" }
    return "\(seconds / 86400) d \(seconds % 86400 / 3600) h"
}
