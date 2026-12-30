import Foundation
import XCTest
@testable import RothwireCore

final class FakeCommandRunner: CommandRunning, @unchecked Sendable {
    struct Stub {
        let match: (String, [String]) -> Bool
        let result: CommandResult
    }

    private let lock = NSLock()
    private var stubs: [Stub] = []
    private var recorded: [(String, [String], Data?)] = []

    func stub(_ executable: String, _ arguments: [String]? = nil, result: CommandResult) {
        lock.lock()
        defer { lock.unlock() }
        let expected = arguments
        stubs.append(Stub(match: { exec, args in
            guard exec == executable else { return false }
            if let expected { return args == expected }
            return true
        }, result: result))
    }

    func stubOutput(_ executable: String, _ arguments: [String]? = nil, _ stdout: String, code: Int32 = 0) {
        stub(executable, arguments, result: CommandResult(exitCode: code, stdout: stdout))
    }

    func stubPrefix(_ executable: String, _ prefix: [String], result: CommandResult) {
        lock.lock()
        defer { lock.unlock() }
        stubs.append(Stub(match: { exec, args in
            exec == executable && Array(args.prefix(prefix.count)) == prefix
        }, result: result))
    }

    func stub(match: @escaping (String, [String]) -> Bool, result: CommandResult) {
        lock.lock()
        defer { lock.unlock() }
        stubs.append(Stub(match: match, result: result))
    }

    func run(_ executable: String, _ arguments: [String], input: Data?, timeout: TimeInterval) -> CommandResult {
        lock.lock()
        defer { lock.unlock() }
        recorded.append((executable, arguments, input))
        for stub in stubs.reversed() where stub.match(executable, arguments) {
            return stub.result
        }
        return CommandResult(exitCode: 127, stderr: "unexpected command in test: \(executable) \(arguments.joined(separator: " "))")
    }

    var invocations: [String] {
        lock.lock()
        defer { lock.unlock() }
        return recorded.map { "\($0.0) \($0.1.joined(separator: " "))" }
    }

    func didRun(_ executable: String, containing part: String) -> Bool {
        invocations.contains { $0.hasPrefix(executable) && $0.contains(part) }
    }

    func recordedInput(for executable: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = recorded.last(where: { $0.0 == executable }), let input = entry.2 else { return nil }
        return String(decoding: input, as: UTF8.self)
    }
}

func makeTempPaths() -> RothwirePaths {
    let base = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("ra-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return RothwirePaths(
        stateDirectory: base.appendingPathComponent("state", isDirectory: true),
        statusDirectory: base.appendingPathComponent("status", isDirectory: true),
        toolsDirectory: base.appendingPathComponent("tools", isDirectory: true),
        wireguardDirectory: base.appendingPathComponent("wireguard", isDirectory: true),
        sshConfigDirectory: base.appendingPathComponent("sshd_config.d", isDirectory: true),
        sshMainConfigURL: base.appendingPathComponent("sshd_config"),
        runDirectory: base.appendingPathComponent("run", isDirectory: true)
    )
}

func writeFile(_ url: URL, _ content: String, mode: Int = 0o644) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? Data(content.utf8).write(to: url)
    try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
}

func makeTestState(features: FeatureFlags = FeatureFlags(ssh: true, vnc: true, wireguard: true, opencode: true), users: [String] = ["alice", "bob"]) -> DesiredState {
    var state = DesiredState(
        features: features,
        users: users,
        wireguard: WireGuardSettings(
            privateKey: WireGuardKey.generatePrivateKey(),
            address: "10.77.0.1/24",
            listenPort: 51820,
            endpoint: "vpn.example.com",
            dns: ""
        ),
        peers: []
    )
    var peer = try! state.addPeer(name: "iPhone")
    peer.createdAt = Date(timeIntervalSince1970: 1_700_000_000)
    if let index = state.peers.firstIndex(where: { $0.id == peer.id }) {
        state.peers[index] = peer
    }
    return state
}

/// Forwards to a base runner and delays matching commands, to simulate slow probes.
final class DelayedCommandRunner: CommandRunning, @unchecked Sendable {
    let base: FakeCommandRunner
    let delay: TimeInterval
    let matches: (String, [String]) -> Bool

    init(base: FakeCommandRunner, delay: TimeInterval, matches: @escaping (String, [String]) -> Bool) {
        self.base = base
        self.delay = delay
        self.matches = matches
    }

    func run(_ executable: String, _ arguments: [String], input: Data?, timeout: TimeInterval) -> CommandResult {
        if matches(executable, arguments) {
            usleep(useconds_t(delay * 1_000_000))
        }
        return base.run(executable, arguments, input: input, timeout: timeout)
    }
}
