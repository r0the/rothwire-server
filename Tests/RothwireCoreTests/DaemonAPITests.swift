import Darwin
import XCTest
@testable import RothwireCore

final class DaemonAPITests: XCTestCase {
    func testEngineStateAPIRevisionAndConflict() throws {
        let paths = makeTempPaths()
        let engine = DaemonEngine(paths: paths, runner: FakeCommandRunner())
        let initial = engine.apiGetState()
        XCTAssertFalse(initial.exists)

        let state = makeTestState(users: ["alice"])
        let created = try engine.apiSetState(state, expectedRevision: nil, createOnly: true)
        XCTAssertTrue(created.exists)
        XCTAssertNotNil(created.revision)

        XCTAssertThrowsError(try engine.apiSetState(state, expectedRevision: nil, createOnly: true))

        var changed = state
        changed.features.ssh = false
        let updated = try engine.apiSetState(
            changed,
            expectedRevision: created.revision,
            createOnly: false
        )
        XCTAssertEqual(updated.state?.features.ssh, false)

        XCTAssertThrowsError(try engine.apiSetState(
            changed,
            expectedRevision: created.revision,
            createOnly: false
        ))
    }

    func testAPISetStateReconcilesAndPublishesFreshChecks() throws {
        let system = makeHealthySystem(
            state: makeTestState(features: FeatureFlags(ssh: true), users: ["alice"])
        )
        let paths = system.paths
        try StateStore(paths: paths).save(system.state)
        let engine = DaemonEngine(paths: paths, runner: system.runner, checkInterval: 1)
        let current = engine.apiGetState()
        var disabled = system.state
        disabled.features.ssh = false

        system.runner.stubOutput("/bin/launchctl", ["print-disabled", "system"],
                          "\"com.apple.screensharing\" => disabled\n\"com.openssh.sshd\" => disabled\n")
        system.runner.stubOutput("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"],
                          "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\n")

        _ = try engine.apiSetState(
            disabled,
            expectedRevision: current.revision,
            createOnly: false
        )

        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.sshDropInURL.path))
        let snapshot = try XCTUnwrap(StatusStore(paths: paths).load())
        XCTAssertEqual(snapshot.check(id: "ssh.service")?.state, .ok)
        XCTAssertEqual(snapshot.check(id: "ssh.config")?.state, .disabled)
        XCTAssertNotNil(snapshot.latestReconcile)
    }

    func testInvalidStateIsReturnedAsError() throws {
        let paths = makeTempPaths()
        let engine = DaemonEngine(paths: paths, runner: FakeCommandRunner())
        var state = makeTestState(users: ["alice"])
        state.wireguard.listenPort = 70000
        try FileManager.default.createDirectory(at: paths.stateDirectory, withIntermediateDirectories: true)
        try StateStore.encode(state).write(to: paths.stateFileURL)

        let result = engine.apiGetState()
        XCTAssertTrue(result.exists)
        XCTAssertNil(result.state)
        XCTAssertNotNil(result.error)
    }

    func testSocketRoundTrip() throws {
        let paths = makeTempPaths()
        let engine = DaemonEngine(paths: paths, runner: FakeCommandRunner())
        let socketURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ra-api-\(UUID().uuidString).sock")
        let currentUser = try self.currentUser()
        let runner = FakeCommandRunner()
        runner.stubOutput("/usr/bin/id", ["-Gn", currentUser.name], "staff admin\n")
        let server = DaemonAPIServer(engine: engine, runner: runner, socketURL: socketURL)
        try server.start()
        defer { server.stop() }

        let client = DaemonAPIClient(socketURL: socketURL)
        let initial = try client.getState()
        XCTAssertFalse(initial.exists)

        let state = makeTestState(users: ["alice"])
        let created = try client.setState(state, expectedRevision: nil, createOnly: true)
        XCTAssertTrue(created.exists)
        XCTAssertEqual(created.state, state)
    }

    func testAdminGroupMembershipAuthorizesUser() {
        let engine = DaemonEngine(paths: makeTempPaths(), runner: FakeCommandRunner())
        let runner = FakeCommandRunner()
        runner.stubOutput("/usr/bin/id", ["-Gn", "alice"], "staff admin\n")
        let server = DaemonAPIServer(engine: engine, runner: runner)

        XCTAssertTrue(server.isAuthorized(username: "alice"))
        XCTAssertEqual(runner.invocations, ["/usr/bin/id -Gn alice"])
    }

    func testNonAdminGroupMembershipIsRejected() {
        let engine = DaemonEngine(paths: makeTempPaths(), runner: FakeCommandRunner())
        let runner = FakeCommandRunner()
        runner.stubOutput("/usr/bin/id", ["-Gn", "bob"], "staff notadmin\n")
        let server = DaemonAPIServer(engine: engine, runner: runner)

        XCTAssertFalse(server.isAuthorized(username: "bob"))
    }

    func testGroupLookupFailureIsRejected() {
        let engine = DaemonEngine(paths: makeTempPaths(), runner: FakeCommandRunner())
        let runner = FakeCommandRunner()
        runner.stub(
            "/usr/bin/id",
            ["-Gn", "alice"],
            result: CommandResult(exitCode: 1, stderr: "unknown user")
        )
        let server = DaemonAPIServer(engine: engine, runner: runner)

        XCTAssertFalse(server.isAuthorized(username: "alice"))
    }

    func testRootIsAllowedWithoutGroupLookup() {
        let engine = DaemonEngine(paths: makeTempPaths(), runner: FakeCommandRunner())
        let runner = FakeCommandRunner()
        let server = DaemonAPIServer(engine: engine, runner: runner)

        XCTAssertTrue(server.isAuthorized(peerUID: 0))
        XCTAssertTrue(runner.invocations.isEmpty)
    }

    func testNonAdminPeerReceivesUnauthorizedResponse() throws {
        let currentUser = try self.currentUser()
        guard currentUser.uid != 0 else {
            throw XCTSkip("A non-root peer is required for this socket test")
        }
        let engine = DaemonEngine(paths: makeTempPaths(), runner: FakeCommandRunner())
        let runner = FakeCommandRunner()
        runner.stubOutput("/usr/bin/id", ["-Gn", currentUser.name], "staff\n")
        let socketURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ra-api-\(UUID().uuidString).sock")
        let server = DaemonAPIServer(engine: engine, runner: runner, socketURL: socketURL)
        try server.start()
        defer { server.stop() }

        let client = DaemonAPIClient(socketURL: socketURL)
        XCTAssertThrowsError(try client.getState()) { error in
            guard let apiError = error as? DaemonAPIError else {
                XCTFail("Expected DaemonAPIError, got \(error)")
                return
            }
            XCTAssertEqual(
                apiError,
                .unauthorized("Administratorrechte in der admin-Gruppe erforderlich")
            )
            XCTAssertEqual(
                error.localizedDescription,
                "Zugriff verweigert: Administratorrechte in der admin-Gruppe erforderlich"
            )
        }
    }

    func testServerSurvivesDisconnectedClient() throws {
        let engine = DaemonEngine(paths: makeTempPaths(), runner: FakeCommandRunner())
        let currentUser = try self.currentUser()
        let runner = FakeCommandRunner()
        runner.stubOutput("/usr/bin/id", ["-Gn", currentUser.name], "staff admin\n")
        let socketURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ra-api-\(UUID().uuidString).sock")
        let server = DaemonAPIServer(engine: engine, runner: runner, socketURL: socketURL)
        try server.start()
        defer { server.stop() }

        let fd = socket(AF_UNIX, Int32(SOCK_STREAM), 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        if fd >= 0 {
            try DaemonAPISocket.connectSocket(fd, to: socketURL)
            close(fd)
        }
        usleep(150_000)

        let client = DaemonAPIClient(socketURL: socketURL)
        let state = try client.getState()
        XCTAssertFalse(state.exists)
    }

    private func currentUser() throws -> (uid: uid_t, name: String) {
        let uid = geteuid()
        guard let entry = getpwuid(uid), let namePointer = entry.pointee.pw_name else {
            throw XCTSkip("The current user could not be resolved")
        }
        return (uid, String(cString: namePointer))
    }
}
