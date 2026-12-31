import XCTest
@testable import RothwireCore

final class SSHKeyAlgorithmsTests: XCTestCase {
    func testAnalysisClassifiesAlgorithmsAndIgnoresComments() {
        let content = """
        # comment
        ssh-mldsa44-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITest alice@test
        ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITest classical@test
        ssh-mldsa87-p384-cert AAAAC3NzaC1lZDI1NTE5AAAAITest cert@test
        unknown-algorithm AAAAC3NzaC1lZDI1NTE5AAAAITest unknown@test
        """
        let analysis = SSHKeyAlgorithms.analyze(content)
        XCTAssertEqual(analysis.postQuantumCount, 2)
        XCTAssertEqual(analysis.classicalCount, 1)
        XCTAssertEqual(analysis.unknownCount, 1)
        XCTAssertEqual(analysis.entryCount, 4)
    }

    func testAlgorithmParserHandlesOptionsMarkersAndUnknownTypes() {
        let options = "command=\"echo hello\",no-port-forwarding ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITest"
        XCTAssertEqual(SSHKeyAlgorithms.algorithm(in: options), "ssh-ed25519")
        let marker = "@cert-authority ssh-mldsa87-p384-cert AAAAC3NzaC1lZDI1NTE5AAAAITest"
        XCTAssertEqual(SSHKeyAlgorithms.algorithm(in: marker), "ssh-mldsa87-p384-cert")
        let unknown = "unknown-algorithm AAAAABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
        XCTAssertEqual(SSHKeyAlgorithms.algorithm(in: unknown), "unknown-algorithm")
    }

    func testPostQuantumCheckAcceptsHybridKeysAndWarnsForClassicalKeys() throws {
        let system = makeHealthySystem()
        let evaluator = CheckEvaluator(paths: system.paths)
        var results = evaluator.evaluate(
            state: system.state,
            runner: system.runner,
            runtime: system.runtime,
            isRoot: false
        )
        var check = try XCTUnwrap(results.first { $0.id == "ssh.user.alice.pq" })
        XCTAssertEqual(check.state, .ok)
        XCTAssertEqual(check.actual, "1 Post-Quantum-Hybrid-Schlüssel")
        let english = AppLocalizer(language: .english).check(check)
        XCTAssertEqual(english.title, "Post-quantum SSH key alice")
        XCTAssertEqual(english.actual, "1 post-quantum hybrid keys")

        let home = system.paths.stateDirectory.deletingLastPathComponent()
            .appendingPathComponent("home-alice", isDirectory: true)
        writeFile(
            home.appendingPathComponent(".ssh/authorized_keys"),
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITest alice@test\n",
            mode: 0o600
        )
        results = evaluator.evaluate(
            state: system.state,
            runner: system.runner,
            runtime: system.runtime,
            isRoot: false
        )
        check = try XCTUnwrap(results.first { $0.id == "ssh.user.alice.pq" })
        XCTAssertEqual(check.state, .warning)
        XCTAssertTrue(check.actual.contains("klassische"))
        let englishWarning = AppLocalizer(language: .english).check(check)
        XCTAssertEqual(englishWarning.actual, "1 classical keys, 0 post-quantum keys")
    }
}
