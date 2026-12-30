import XCTest
@testable import RothwireCore

final class ProcessCommandRunnerTests: XCTestCase {
    func testCapturesStdoutAndStderr() {
        let result = ProcessCommandRunner().run("/bin/sh", ["-c", "echo hello; echo oops >&2"], input: nil, timeout: 5)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "hello")
        XCTAssertEqual(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines), "oops")
        XCTAssertTrue(result.ok)
        XCTAssertTrue(result.combinedOutput.contains("hello"))
        XCTAssertTrue(result.combinedOutput.contains("oops"))
    }

    func testPassesStdin() {
        let result = ProcessCommandRunner().run("/bin/cat", [], input: Data("abc\n".utf8), timeout: 5)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout, "abc\n")
    }

    func testNonZeroExitAndMissingExecutable() {
        let result = ProcessCommandRunner().run("/bin/sh", ["-c", "exit 3"], input: nil, timeout: 5)
        XCTAssertEqual(result.exitCode, 3)
        XCTAssertFalse(result.ok)
        let missing = ProcessCommandRunner().run("/nonexistent/tool", [], input: nil, timeout: 5)
        XCTAssertEqual(missing.exitCode, 127)
    }

    func testTimeout() {
        let result = ProcessCommandRunner().run("/bin/sleep", ["5"], input: nil, timeout: 0.5)
        XCTAssertEqual(result.exitCode, 124)
        XCTAssertTrue(result.stderr.contains("timeout"))
    }

    func testTimeoutKillsProcessGroup() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ra-process-group-\(UUID().uuidString)", isDirectory: true)
        let marker = base.appendingPathComponent("fired")
        let script = base.appendingPathComponent("spawn.sh")
        writeFile(script, "#!/bin/sh\n( sleep 1; echo fired > \"\(marker.path)\" ) &\nsleep 5\n", mode: 0o755)
        defer { try? FileManager.default.removeItem(at: base) }

        let result = ProcessCommandRunner().run(script.path, [], input: nil, timeout: 0.2)
        XCTAssertEqual(result.exitCode, 124)
        usleep(1_200_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testLargeInputDoesNotBlockTimeout() {
        let input = Data(repeating: 0x61, count: 4 * 1024 * 1024)
        let start = Date()
        let result = ProcessCommandRunner().run(
            "/bin/sh", ["-c", "sleep 5"], input: input, timeout: 0.2
        )
        XCTAssertEqual(result.exitCode, 124)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.0)
    }

    func testOutputIsLimited() {
        let result = ProcessCommandRunner().run(
            "/bin/sh", ["-c", "yes x | head -c 2097152"], input: nil, timeout: 3
        )
        XCTAssertLessThanOrEqual(result.stdout.utf8.count, 1_048_576)
    }
}
