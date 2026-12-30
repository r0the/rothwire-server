import XCTest
@testable import RemoteAccessCore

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
}
