import XCTest
@testable import RothwireCore

final class EngineTests: XCTestCase {
    func testEnginePublishesStatusAndAppliesStateChanges() throws {
        let system = makeHealthySystem(state: makeTestState(features: FeatureFlags(ssh: true), users: ["alice", "bob"]))
        let paths = system.paths
        let store = StateStore(paths: paths)
        let statusStore = StatusStore(paths: paths)
        let state = system.state
        try store.save(state)
        try? FileManager.default.removeItem(at: paths.sshDropInURL)

        let engine = DaemonEngine(paths: paths, runner: system.runner, checkInterval: 1)
        engine.tick()
        let first = try XCTUnwrap(statusStore.load())
        XCTAssertTrue(first.stateLoaded)
        XCTAssertNil(first.stateError)
        XCTAssertFalse(first.checks.isEmpty)
        XCTAssertEqual(first.check(id: "ssh.service")?.state, .ok)
        XCTAssertEqual(first.check(id: "ssh.config")?.state, .ok)
        XCTAssertEqual(first.check(id: "wg.interface")?.state, .disabled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.sshDropInURL.path))
        XCTAssertTrue(first.recentEvents.contains { $0.message.contains("SSH-Drop-in geschrieben") }, "\(first.recentEvents.map(\.message))")

        // Turn SSH off: the reconciler removes the drop-in and disables the service.
        var off = state
        off.features = FeatureFlags()
        try store.save(off)
        // Model the successful disable operation for the subsequent checks.
        system.runner.stubOutput("/bin/launchctl", ["print-disabled", "system"],
                          "\"com.apple.screensharing\" => disabled\n\"com.openssh.sshd\" => disabled\n")
        system.runner.stubOutput("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"],
                          "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\n")
        engine.tick(now: Date().addingTimeInterval(1))
        let second = try XCTUnwrap(statusStore.load())
        let offStateCheckIDs: Set<String> = ["ssh.service", "vnc.service", "vnc.listen"]
        XCTAssertEqual(second.check(id: "ssh.service")?.state, .ok)
        XCTAssertEqual(second.check(id: "vnc.service")?.state, .ok)
        XCTAssertEqual(second.check(id: "vnc.listen")?.state, .ok)
        XCTAssertTrue(second.checks.filter { $0.feature != nil && !offStateCheckIDs.contains($0.id) }
            .allSatisfy { $0.state == .disabled })
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.sshDropInURL.path))
        XCTAssertTrue(second.recentEvents.contains { $0.message.contains("SSH-Drop-in entfernt") }, "\(second.recentEvents.map(\.message))")
        XCTAssertEqual(second.check(id: "macos.sleep")?.state, .disabled)
    }

    func testEngineReportsInvalidState() throws {
        let system = makeHealthySystem(state: makeTestState(features: FeatureFlags(ssh: true), users: ["alice"]))
        let paths = system.paths
        let store = StateStore(paths: paths)
        let statusStore = StatusStore(paths: paths)
        try store.save(system.state)

        let engine = DaemonEngine(paths: paths, runner: system.runner, checkInterval: 1)
        engine.tick()
        XCTAssertTrue(try XCTUnwrap(statusStore.load()).stateLoaded)

        writeFile(paths.stateFileURL, "{ not json")
        engine.tick(now: Date().addingTimeInterval(1))
        let status = try XCTUnwrap(statusStore.load())
        XCTAssertNotNil(status.stateError)
        // Invalid desired state fails closed instead of keeping old access active.
        XCTAssertFalse(status.stateLoaded)
    }

    func testEngineMissingStateDisablesManagedFeatures() throws {
        let system = makeHealthySystem(
            state: makeTestState(features: FeatureFlags(ssh: true, wireguard: true), users: ["alice"])
        )
        let paths = system.paths
        try StateStore(paths: paths).save(system.state)
        let engine = DaemonEngine(paths: paths, runner: system.runner, checkInterval: 1)
        engine.tick()
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.sshDropInURL.path))

        try FileManager.default.removeItem(at: paths.stateFileURL)
        engine.tick(now: Date().addingTimeInterval(1))
        let status = try XCTUnwrap(StatusStore(paths: paths).load())
        XCTAssertFalse(status.stateLoaded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.sshDropInURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.wireguardConfigURL.path))
    }

    func testEngineProbesPublicEndpointAndPublishesIt() throws {
        let paths = makeTempPaths()
        let runner = FakeCommandRunner()
        var state = makeTestState(features: FeatureFlags(wireguard: true), users: ["alice"])
        state.wireguard.endpoint = ""
        try StateStore(paths: paths).save(state)

        runner.stubOutput("/sbin/route", ["-n", "get", "default"], "   interface: en0\n")
        runner.stubOutput("/usr/sbin/ipconfig", ["getifaddr", "en0"], "192.168.50.10\n")
        runner.stub(match: { exec, args in
            exec == "/usr/bin/curl" && args.contains("https://api.ipify.org")
        }, result: CommandResult(exitCode: 0, stdout: "198.51.100.23\n"))
        runner.stub("/bin/sh", result: CommandResult(
            exitCode: 0,
            stdout: "IP 81.6.41.187.41234 > 198.51.100.23.51820: UDP, length 12\n"
        ))

        let engine = DaemonEngine(paths: paths, runner: runner, checkInterval: 1)
        // The probe runs asynchronously; tick until the result is published.
        var tickNow = Date()
        var status: StatusSnapshot?
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            engine.tick(now: tickNow)
            status = StatusStore(paths: paths).load()
            if status?.endpoint?.publicReachable == true,
               status?.check(id: "wg.endpoint")?.actual.contains("öffentliche IP") == true {
                break
            }
            usleep(20_000)
            tickNow = tickNow.addingTimeInterval(1.1)
        }

        let final = try XCTUnwrap(status)
        XCTAssertEqual(final.endpoint?.publicIP, "198.51.100.23")
        XCTAssertEqual(final.endpoint?.localIP, "192.168.50.10")
        XCTAssertEqual(final.endpoint?.publicReachable, true)
        XCTAssertEqual(final.check(id: "wg.publicip")?.state, .ok)
        XCTAssertEqual(final.check(id: "wg.endpoint.reachable")?.state, .ok)
        XCTAssertTrue(final.check(id: "wg.endpoint")?.actual.contains("198.51.100.23:51820 (öffentliche IP)") ?? false)
    }

    func testEngineTickIsNotBlockedByEndpointProbe() throws {
        let paths = makeTempPaths()
        let base = FakeCommandRunner()
        var state = makeTestState(features: FeatureFlags(wireguard: true), users: ["alice"])
        state.wireguard.endpoint = ""
        try StateStore(paths: paths).save(state)

        base.stubOutput("/sbin/route", ["-n", "get", "default"], "   interface: en0\n")
        base.stubOutput("/usr/sbin/ipconfig", ["getifaddr", "en0"], "192.168.50.10\n")
        base.stub(match: { exec, args in
            exec == "/usr/bin/curl" && args.contains("https://api.ipify.org")
        }, result: CommandResult(exitCode: 0, stdout: "198.51.100.23\n"))
        base.stub("/bin/sh", result: CommandResult(exitCode: 0, stdout: ""))
        let slow = DelayedCommandRunner(base: base, delay: 1.5) { exec, _ in exec == "/usr/bin/curl" }
        let engine = DaemonEngine(paths: paths, runner: slow, checkInterval: 1)

        let start = Date()
        engine.tick()
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 1.0, "tick darf nicht auf die Endpoint-Probe warten")

        var published = false
        let deadline = Date().addingTimeInterval(5)
        var tickNow = Date()
        while Date() < deadline {
            if StatusStore(paths: paths).load()?.endpoint?.publicIP == "198.51.100.23" {
                published = true
                break
            }
            usleep(20_000)
            tickNow = tickNow.addingTimeInterval(1.1)
            engine.tick(now: tickNow)
        }
        XCTAssertTrue(published, "Probe-Ergebnis sollte nach kurzer Zeit im Status stehen")
    }

    func testEnginePublishesDesiredStateRevision() throws {
        let paths = makeTempPaths()
        let state = makeTestState(features: FeatureFlags())
        try StateStore(paths: paths).save(state)
        let engine = DaemonEngine(paths: paths, runner: FakeCommandRunner(), checkInterval: 1)
        engine.tick()
        let snapshot = try XCTUnwrap(StatusStore(paths: paths).load())
        let data = try Data(contentsOf: paths.stateFileURL)
        XCTAssertEqual(snapshot.stateRevision, StateStore.revision(for: data))
    }

    func testEngineWithoutStateWritesEmptySnapshot() throws {
        let paths = makeTempPaths()
        let runner = FakeCommandRunner()
        let engine = DaemonEngine(paths: paths, runner: runner, checkInterval: 1)
        engine.tick()
        let status = try XCTUnwrap(StatusStore(paths: paths).load())
        XCTAssertFalse(status.stateLoaded)
        XCTAssertTrue(status.checks.isEmpty)
        XCTAssertEqual(status.daemon.version, rothwireVersion)
    }
}

final class WireGuardSupervisorTests: XCTestCase {
    func testSupervisorStartsAppliesPeersAndStops() throws {
        let paths = makeTempPaths()
        let state = makeTestState(features: FeatureFlags(wireguard: true), users: ["alice"])
        let fm = FileManager.default
        try fm.createDirectory(at: paths.toolsDirectory, withIntermediateDirectories: true)
        let fakeGo = """
        #!/bin/sh
        echo utun9 > "$WG_TUN_NAME_FILE"
        : > "$(dirname "$WG_TUN_NAME_FILE")/utun9.sock"
        while true; do sleep 0.2; done
        """
        writeFile(paths.toolsDirectory.appendingPathComponent("wireguard-go"), fakeGo, mode: 0o755)
        writeFile(paths.toolsDirectory.appendingPathComponent("wg"), "#!/bin/sh\nexit 0\n", mode: 0o755)

        let runner = FakeCommandRunner()
        runner.stubOutput("/bin/ps", ["-axo", "pid=,command="], "")
        runner.stubOutput("/sbin/ifconfig", ["utun9", "inet", "10.77.0.1/24", "10.77.0.1", "alias", "up"], "")
        runner.stubOutput("/sbin/route", ["add", "-inet", "10.77.0.0/24", "-interface", "utun9"], "")
        let wgPath = paths.toolsDirectory.appendingPathComponent("wg").path
        runner.stubPrefix(wgPath, ["setconf", "utun9"], result: CommandResult(exitCode: 0))
        let peer = state.peers[0]
        let dump = [
            "cHJpdmF0ZQ==\tc2VydmVy\t51820\toff",
            "\(peer.publicKey)\t(none)\t203.0.113.5:51820\t10.77.0.2/32\t\(Int(Date().timeIntervalSince1970) - 20)\t100\t200\t25",
        ].joined(separator: "\n")
        runner.stub(wgPath, ["show", "utun9", "dump"], result: CommandResult(exitCode: 0, stdout: dump + "\n"))

        let supervisor = WireGuardSupervisor(paths: paths, runner: runner)
        defer { _ = supervisor.stop(reason: "Testende") }

        let first = supervisor.tick(state: state)
        XCTAssertEqual(first.errors, [])
        XCTAssertTrue(supervisor.isRunning)
        XCTAssertEqual(supervisor.interface, "utun9")
        XCTAssertTrue(first.changes.contains("WireGuard-Tunnel gestartet (utun9)"), "\(first.changes)")
        XCTAssertTrue(first.changes.contains("Tunnel-Konfiguration geschrieben"), "\(first.changes)")
        let conf = try String(contentsOf: paths.wireguardConfigURL, encoding: .utf8)
        XCTAssertEqual(conf, WireGuardConfig.renderServerConf(state))
        let attrs = try fm.attributesOfItem(atPath: paths.wireguardConfigURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertTrue(runner.didRun(wgPath, containing: "setconf utun9"))

        let runtime = try XCTUnwrap(supervisor.refreshRuntime())
        XCTAssertEqual(runtime.interface, "utun9")
        XCTAssertEqual(runtime.listenPort, 51820)
        XCTAssertEqual(runtime.peers.count, 1)
        XCTAssertEqual(runtime.peers[0].publicKey, peer.publicKey)

        // Nothing changed: no new actions.
        let idle = supervisor.tick(state: state)
        XCTAssertTrue(idle.isEmpty, "\(idle.changes) \(idle.errors)")

        // New peer: applied live via wg setconf without restarting the process.
        var withSecond = state
        _ = try withSecond.addPeer(name: "Laptop")
        let updated = supervisor.tick(state: withSecond)
        XCTAssertEqual(updated.errors, [])
        XCTAssertTrue(updated.changes.contains("WireGuard-Peers/Konfiguration angewendet"), "\(updated.changes)")
        XCTAssertTrue(supervisor.isRunning)
        let updatedConf = try String(contentsOf: paths.wireguardConfigURL, encoding: .utf8)
        XCTAssertTrue(updatedConf.contains("10.77.0.3/32"))

        // Disabling removes the tunnel and the managed config file.
        var off = withSecond
        off.features.wireguard = false
        let stopped = supervisor.tick(state: off)
        XCTAssertFalse(supervisor.isRunning, "Supervisor sollte gestoppt sein")
        XCTAssertTrue(stopped.changes.contains("WireGuard-Tunnel gestoppt (deaktiviert)"), "\(stopped.changes)")
        XCTAssertFalse(fm.fileExists(atPath: paths.wireguardConfigURL.path))
        XCTAssertNil(supervisor.refreshRuntime())
    }

    func testSupervisorReportsMissingTools() {
        let paths = makeTempPaths()
        let state = makeTestState(features: FeatureFlags(wireguard: true), users: ["alice"])
        let runner = FakeCommandRunner()
        runner.stubOutput("/bin/ps", ["-axo", "pid=,command="], "")
        let supervisor = WireGuardSupervisor(paths: paths, runner: runner)
        let outcome = supervisor.tick(state: state)
        XCTAssertFalse(supervisor.isRunning)
        XCTAssertNotNil(supervisor.lastError)
        XCTAssertTrue(supervisor.lastError?.contains("fehlen") ?? false)
        XCTAssertTrue(outcome.changes.contains("Tunnel-Konfiguration geschrieben") || outcome.changes.isEmpty)
    }
}
