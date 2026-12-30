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
        let server = DaemonAPIServer(engine: engine, ownerUID: geteuid(), socketURL: socketURL)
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
}
