import Foundation

public struct WireGuardSupervisorError: Error, LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Supervises the bundled `wireguard-go` userspace process for the server
/// tunnel. The daemon is the only owner of the tunnel; there is no wg-quick.
public final class WireGuardSupervisor {
    public let paths: RemoteAccessPaths
    public let tools: ToolPaths
    private let runner: CommandRunning

    private var process: Process?
    private var interfaceName: String?
    private var appliedSetconf: String?
    private var nextAttemptAt: Date?
    private var backoff: TimeInterval = 1
    public private(set) var lastError: String?

    public init(paths: RemoteAccessPaths, tools: ToolPaths? = nil, runner: CommandRunning) {
        self.paths = paths
        self.tools = tools ?? ToolPaths(directory: paths.toolsDirectory)
        self.runner = runner
        cleanupOrphanedTunnels()
    }

    public var isRunning: Bool {
        process?.isRunning ?? false
    }

    public var interface: String? {
        interfaceName
    }

    /// Applies the WireGuard part of the desired state and keeps the tunnel alive.
    /// Called on every daemon loop iteration; cheap when nothing changed.
    public func tick(state: DesiredState) -> ReconcileOutcome {
        var out = ReconcileOutcome()

        guard state.features.wireguard else {
            if process != nil {
                out.merge(stop(reason: "deaktiviert"))
            }
            removeManagedConfigIfPresent(&out)
            lastError = nil
            nextAttemptAt = nil
            backoff = 1
            return out
        }

        guard tools.missingTools.isEmpty else {
            if process == nil {
                lastError = "WireGuard-Werkzeuge fehlen: \(tools.missingTools.joined(separator: ", "))"
            }
            return out
        }

        // Reap a child that died unexpectedly.
        if let child = process, !child.isRunning {
            child.waitUntilExit()
            let status = child.terminationStatus
            process = nil
            interfaceName = nil
            appliedSetconf = nil
            lastError = "wireguard-go beendete sich (Status \(status))"
            out.errors.append("wireguard-go beendete sich (Status \(status)); Neustart wird versucht.")
        }

        let wantedConf = WireGuardConfig.renderServerConf(state)
        if writeConfigFile(wantedConf) {
            out.changes.append("Tunnel-Konfiguration geschrieben")
        }

        let setconf = WireGuardConfig.renderSetconf(state)

        if process == nil {
            if let next = nextAttemptAt, Date() < next {
                return out
            }
            do {
                try start(state: state, setconf: setconf)
                backoff = 1
                nextAttemptAt = nil
                lastError = nil
                out.changes.append("WireGuard-Tunnel gestartet (\(interfaceName ?? "?"))")
            } catch {
                let message = error.localizedDescription
                lastError = message
                out.errors.append("WireGuard-Tunnel konnte nicht gestartet werden: \(message)")
                nextAttemptAt = Date().addingTimeInterval(backoff)
                backoff = min(backoff * 2, 30)
            }
            return out
        }

        if appliedSetconf != setconf, let iface = interfaceName {
            let result = applySetconf(iface: iface, setconf: setconf)
            if result.ok {
                appliedSetconf = setconf
                out.changes.append("WireGuard-Peers/Konfiguration angewendet")
            } else {
                lastError = "wg setconf: \(result.combinedOutput)"
                out.errors.append("WireGuard-Peers konnten nicht angewendet werden: \(result.combinedOutput)")
            }
        }
        return out
    }

    @discardableResult
    public func stop(reason: String) -> ReconcileOutcome {
        var out = ReconcileOutcome()
        guard let child = process else { return out }
        terminate(child)
        process = nil
        interfaceName = nil
        appliedSetconf = nil
        nextAttemptAt = nil
        backoff = 1
        out.changes.append("WireGuard-Tunnel gestoppt (\(reason))")
        return out
    }

    /// Reads live tunnel state via `wg show <interface> dump`.
    public func refreshRuntime() -> WireGuardRuntime? {
        guard let iface = interfaceName, let child = process, child.isRunning else { return nil }
        let result = runner.run(tools.wg.path, ["show", iface, "dump"], timeout: 3)
        guard result.ok, var runtime = WireGuardConfig.parseDump(result.stdout) else { return nil }
        runtime.interface = iface
        return runtime
    }

    // MARK: - Internals

    private func start(state: DesiredState, setconf: String) throws {
        let fm = FileManager.default
        let runDir = paths.runDirectory
        try? fm.createDirectory(at: runDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let nameFile = paths.nameFileURL
        try? fm.removeItem(at: nameFile)

        let child = Process()
        child.executableURL = tools.wireguardGo
        child.arguments = ["utun"]
        var env = ProcessInfo.processInfo.environment
        env["WG_TUN_NAME_FILE"] = nameFile.path
        env["WG_PROCESS_FOREGROUND"] = "1"
        child.environment = env
        child.standardInput = FileHandle.nullDevice
        // stdout/stderr stay inherited so wireguard-go logs end up in the daemon log.

        do {
            try child.run()
        } catch {
            throw WireGuardSupervisorError("wireguard-go konnte nicht gestartet werden: \(error.localizedDescription)")
        }

        do {
            guard let iface = try waitForInterface(child: child, nameFile: nameFile) else {
                throw WireGuardSupervisorError("wireguard-go meldete kein Interface")
            }
            try? fm.removeItem(at: nameFile)

            let sock = runDir.appendingPathComponent("\(iface).sock")
            var sockReady = false
            for _ in 0..<40 {
                if fm.fileExists(atPath: sock.path) { sockReady = true; break }
                if !child.isRunning { throw WireGuardSupervisorError("wireguard-go beendete sich vor dem UAPI-Socket") }
                usleep(100_000)
            }
            guard sockReady else {
                throw WireGuardSupervisorError("wireguard-go erstellte keinen UAPI-Socket")
            }

            guard let cidr = Cidr4(state.wireguard.address) else {
                throw WireGuardSupervisorError("ungültige Tunneladresse: \(state.wireguard.address)")
            }
            let addressResult = runner.run(
                "/sbin/ifconfig",
                [iface, "inet", state.wireguard.address, cidr.ip, "alias", "up"],
                timeout: 5
            )
            guard addressResult.ok else {
                throw WireGuardSupervisorError("ifconfig fehlgeschlagen: \(addressResult.combinedOutput)")
            }

            if cidr.prefix < 31 {
                let routeResult = runner.run(
                    "/sbin/route",
                    ["add", "-inet", cidr.subnet, "-interface", iface],
                    timeout: 5
                )
                let combined = routeResult.combinedOutput.lowercased()
                if !routeResult.ok && !combined.contains("exist") {
                    throw WireGuardSupervisorError("route add fehlgeschlagen: \(routeResult.combinedOutput)")
                }
            }

            let setconfResult = applySetconf(iface: iface, setconf: setconf)
            guard setconfResult.ok else {
                throw WireGuardSupervisorError("wg setconf fehlgeschlagen: \(setconfResult.combinedOutput)")
            }

            process = child
            interfaceName = iface
            appliedSetconf = setconf
        } catch {
            terminate(child)
            try? fm.removeItem(at: nameFile)
            throw error
        }
    }

    private func waitForInterface(child: Process, nameFile: URL) throws -> String? {
        for _ in 0..<60 {
            if let text = try? String(contentsOfFile: nameFile.path, encoding: .utf8) {
                let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    guard name.hasPrefix("utun"), name.dropFirst(4).allSatisfy({ $0.isNumber }) else {
                        throw WireGuardSupervisorError("wireguard-go meldete ungültiges Interface: \(name)")
                    }
                    return name
                }
            }
            if !child.isRunning {
                throw WireGuardSupervisorError("wireguard-go beendete sich vorzeitig (Status \(child.terminationStatus))")
            }
            usleep(100_000)
        }
        return nil
    }

    private func terminate(_ child: Process) {
        if child.isRunning {
            child.terminate()
            let deadline = Date().addingTimeInterval(2)
            while child.isRunning && Date() < deadline {
                usleep(50_000)
            }
            if child.isRunning {
                kill(child.processIdentifier, SIGKILL)
            }
        }
        child.waitUntilExit()
    }

    private func applySetconf(iface: String, setconf: String) -> CommandResult {
        runner.run(tools.wg.path, ["setconf", iface, "/dev/stdin"], input: Data(setconf.utf8), timeout: 5)
    }

    private func writeConfigFile(_ content: String) -> Bool {
        let url = paths.wireguardConfigURL
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) {
            try? fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        }
        let data = Data(content.utf8)
        let isRoot = geteuid() == 0
        if let existing = fm.contents(atPath: url.path), existing == data,
           let attrs = try? fm.attributesOfItem(atPath: url.path),
           ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777 == 0o600,
           !isRoot || ((attrs[.ownerAccountID] as? NSNumber)?.intValue ?? -1) == 0 {
            return false
        }
        let temp = parent.appendingPathComponent(".wg0.conf.tmp-\(UUID().uuidString)")
        do {
            try data.write(to: temp, options: [.atomic])
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
            if geteuid() == 0 {
                try? fm.setAttributes([.ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: temp.path)
            }
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: url)
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            try? fm.removeItem(at: temp)
            return false
        }
    }

    private func removeManagedConfigIfPresent(_ out: inout ReconcileOutcome) {
        let url = paths.wireguardConfigURL
        guard let data = FileManager.default.contents(atPath: url.path),
              let text = String(data: data, encoding: .utf8),
              text.contains("Managed by Remote Access") else { return }
        if (try? FileManager.default.removeItem(at: url)) != nil {
            out.changes.append("Tunnel-Konfiguration entfernt")
        }
    }

    /// Kills leftover `wireguard-go` processes that were started from our own
    /// tools directory (e.g. after a daemon crash). Foreign tunnels are never touched.
    private func cleanupOrphanedTunnels() {
        let ps = runner.run("/bin/ps", ["-axo", "pid=,command="], timeout: 5)
        guard ps.ok else { return }
        let marker = tools.wireguardGo.path
        for line in ps.stdout.split(separator: "\n") {
            let text = String(line)
            guard text.contains(marker), !text.contains("grep") else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard let pidString = trimmed.split(separator: " ").first, let pid = Int32(pidString), pid != getpid() else { continue }
            kill(pid, SIGTERM)
            let deadline = Date().addingTimeInterval(1.5)
            while kill(pid, 0) == 0 && Date() < deadline {
                usleep(50_000)
            }
            if kill(pid, 0) == 0 {
                kill(pid, SIGKILL)
            }
        }
    }
}
