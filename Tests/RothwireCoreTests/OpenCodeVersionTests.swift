import XCTest
@testable import RothwireCore

final class OpenCodeVersionTests: XCTestCase {
    func testVersionParsingAndComparison() throws {
        let installed = try XCTUnwrap(OpenCodeVersion.parse("v2.5.1"))
        let latest = try XCTUnwrap(OpenCodeVersion.parse("2.7.0"))
        XCTAssertTrue(installed < latest)
        XCTAssertEqual(try XCTUnwrap(OpenCodeVersion.parse("2.7")), latest)
        let beta2 = try XCTUnwrap(OpenCodeVersion.parse("2.7.0-beta.2"))
        let beta10 = try XCTUnwrap(OpenCodeVersion.parse("2.7.0-beta.10"))
        let beta = try XCTUnwrap(OpenCodeVersion.parse("2.7.0-beta"))
        XCTAssertTrue(beta2 < beta10)
        XCTAssertTrue(beta < latest)
        XCTAssertNil(OpenCodeVersion.parse("not-a-version"))
        XCTAssertNil(OpenCodeVersion.parse("2.7.0-01"))
    }

    func testCheckerReadsInstalledAndOfficialLatestVersion() {
        let runner = FakeCommandRunner()
        runner.stubOutput("/usr/bin/env", ["opencode", "--version"], "opencode v2.5.1\n")
        runner.stubOutput("/usr/bin/curl", ["-fsS", "-m", "5", OpenCode.latestVersionURL],
                          #"{"name":"cli","distribution":"npm","version":"2.7.0"}"#)

        let status = OpenCodeVersionChecker.check(runner: runner)
        guard case .checked(let installed, let latest) = status else {
            XCTFail("Expected a checked version status, got \(status)")
            return
        }
        XCTAssertEqual(installed.description, "2.5.1")
        XCTAssertEqual(latest.description, "2.7.0")
        XCTAssertTrue(runner.didRun("/usr/bin/env", containing: "opencode --version"))
        XCTAssertTrue(runner.didRun("/usr/bin/curl", containing: OpenCode.latestVersionURL))
    }

    func testCheckerReportsInstalledVersionFailureWithoutNetworkRequest() {
        let runner = FakeCommandRunner()
        runner.stub("/usr/bin/env", ["opencode", "--version"],
                    result: CommandResult(exitCode: 127, stderr: "not found"))

        let status = OpenCodeVersionChecker.check(runner: runner)
        guard case .failed(let message) = status else {
            XCTFail("Expected a failure status, got \(status)")
            return
        }
        XCTAssertTrue(message.contains("Installierte Version"))
        XCTAssertFalse(runner.didRun("/usr/bin/curl", containing: OpenCode.latestVersionURL))
    }

    func testCheckerReportsNetworkAndResponseFailures() {
        let offline = FakeCommandRunner()
        offline.stubOutput("/usr/bin/env", ["opencode", "--version"], "v2.5.1\n")
        offline.stub("/usr/bin/curl", ["-fsS", "-m", "5", OpenCode.latestVersionURL],
                     result: CommandResult(exitCode: 7, stderr: "offline"))
        guard case .failed(let offlineMessage) = OpenCodeVersionChecker.check(runner: offline) else {
            XCTFail("Expected an offline failure")
            return
        }
        XCTAssertTrue(offlineMessage.contains("Aktuelle Version"))

        let malformed = FakeCommandRunner()
        malformed.stubOutput("/usr/bin/env", ["opencode", "--version"], "v2.5.1\n")
        malformed.stubOutput("/usr/bin/curl", ["-fsS", "-m", "5", OpenCode.latestVersionURL], "not json")
        guard case .failed(let responseMessage) = OpenCodeVersionChecker.check(runner: malformed) else {
            XCTFail("Expected an invalid response failure")
            return
        }
        XCTAssertTrue(responseMessage.contains(" ungültig"))
    }

    func testCacheReusesResultWithoutRepeatedCommands() {
        let runner = FakeCommandRunner()
        runner.stubOutput("/usr/bin/env", ["opencode", "--version"], "v2.5.1\n")
        runner.stubOutput("/usr/bin/curl", ["-fsS", "-m", "5", OpenCode.latestVersionURL],
                          #"{"name":"cli","distribution":"npm","version":"2.7.0"}"#)
        let cache = OpenCodeVersionCache(refreshInterval: 60)
        let now = Date()

        let first = cache.status(runner: runner, now: now)
        let second = cache.status(runner: runner, now: now.addingTimeInterval(1))
        XCTAssertEqual(first, second)
        guard case .checked(_, _) = second else {
            XCTFail("Expected a checked version status, got \(second)")
            return
        }

        let installedCalls = runner.invocations.filter {
            $0.hasPrefix("/usr/bin/env") && $0.contains("opencode --version")
        }.count
        let networkCalls = runner.invocations.filter {
            $0.hasPrefix("/usr/bin/curl") && $0.contains(OpenCode.latestVersionURL)
        }.count
        XCTAssertEqual(installedCalls, 1)
        XCTAssertEqual(networkCalls, 1)
    }
}
