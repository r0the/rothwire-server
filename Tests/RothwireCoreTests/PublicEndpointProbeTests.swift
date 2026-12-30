import XCTest
@testable import RothwireCore

final class PublicEndpointProbeTests: XCTestCase {
    func testPublicIPv4SkipsFailedServiceAndRejectsNonPublicAddresses() {
        let runner = FakeCommandRunner()
        runner.stub("/usr/bin/curl", ["-4", "-fsS", "-m", "4", "https://api.ipify.org"],
                    result: CommandResult(exitCode: 6, stderr: "offline"))
        runner.stub("/usr/bin/curl", ["-4", "-fsS", "-m", "4", "https://ifconfig.me/ip"],
                    result: CommandResult(exitCode: 0, stdout: " 203.0.113.7 \n"))
        let probe = PublicEndpointProbe(runner: runner)
        XCTAssertEqual(probe.publicIPv4(), "203.0.113.7")
        XCTAssertTrue(PublicEndpointProbe.isPublicIPv4("83.78.188.183"))
        XCTAssertFalse(PublicEndpointProbe.isPublicIPv4("192.168.1.10"))
        XCTAssertFalse(PublicEndpointProbe.isPublicIPv4("10.0.0.1"))
        XCTAssertFalse(PublicEndpointProbe.isPublicIPv4("172.20.1.1"))
        XCTAssertFalse(PublicEndpointProbe.isPublicIPv4("127.0.0.1"))
        XCTAssertFalse(PublicEndpointProbe.isPublicIPv4("not-an-ip"))
    }

    func testPublicIPv4ReturnsNilWhenServicesReturnPrivateAddresses() {
        let runner = FakeCommandRunner()
        for url in PublicEndpointProbe.publicIPServices {
            runner.stub("/usr/bin/curl", ["-4", "-fsS", "-m", "4", url],
                        result: CommandResult(exitCode: 0, stdout: "192.168.1.5\n"))
        }
        XCTAssertNil(PublicEndpointProbe(runner: runner).publicIPv4())
    }

    func testLocalIPv4UsesDefaultRouteInterface() {
        let runner = FakeCommandRunner()
        runner.stubOutput("/sbin/route", ["-n", "get", "default"],
                          "   route to: default\ndestination: default\n    interface: en5\n")
        runner.stubOutput("/usr/sbin/ipconfig", ["getifaddr", "en5"], "192.168.50.10\n")
        let probe = PublicEndpointProbe(runner: runner)
        let local = probe.localIPv4()
        XCTAssertEqual(local?.interface, "en5")
        XCTAssertEqual(local?.address, "192.168.50.10")
        XCTAssertTrue(PublicEndpointProbe.isUsableInterface("en0"))
        XCTAssertFalse(PublicEndpointProbe.isUsableInterface("utun4"))
        XCTAssertFalse(PublicEndpointProbe.isUsableInterface("lo0"))
    }

    func testReachabilityProbeDetectsCapturedPacket() {
        let runner = FakeCommandRunner()
        runner.stub("/bin/sh", result: CommandResult(
            exitCode: 0,
            stdout: "IP 81.6.41.187.41234 > 198.51.100.23.51820: UDP, length 12\n"
        ))
        let probe = PublicEndpointProbe(runner: runner)
        let reachable = probe.probePublicReachability(publicIP: "198.51.100.23", port: 51820, interface: "en0")
        XCTAssertTrue(reachable.reachable)
        XCTAssertTrue(reachable.detail.contains("UDP"))

        let silent = FakeCommandRunner()
        silent.stub("/bin/sh", result: CommandResult(exitCode: 0, stdout: ""))
        let notReachable = PublicEndpointProbe(runner: silent)
            .probePublicReachability(publicIP: "198.51.100.23", port: 51820, interface: "en0")
        XCTAssertFalse(notReachable.reachable)
        XCTAssertTrue(notReachable.detail.contains("51820"))
        XCTAssertTrue(silent.didRun("/bin/sh", containing: "/usr/sbin/tcpdump"))
        XCTAssertTrue(silent.didRun("/bin/sh", containing: "check-host.net"))
    }

    func testReachabilityProbeAcceptsRouterForwardedLocalDestination() {
        let runner = FakeCommandRunner()
        runner.stub("/bin/sh", result: CommandResult(
            exitCode: 0,
            stdout: "IP 81.6.41.187.41234 > 192.168.50.10.51820: UDP, length 12\n"
        ))
        let probe = PublicEndpointProbe(runner: runner)
        let result = probe.probePublicReachability(
            publicIP: "198.51.100.23",
            port: 51820,
            interface: "en0",
            localIP: "192.168.50.10"
        )
        XCTAssertTrue(result.reachable)
        XCTAssertTrue(runner.didRun("/bin/sh", containing: "dst host 198.51.100.23"))
        XCTAssertTrue(runner.didRun("/bin/sh", containing: "dst host 192.168.50.10"))
    }

    func testReachabilityRequiresSuccessfulProbeAndMatchingDestination() {
        let runner = FakeCommandRunner()
        runner.stub("/bin/sh", result: CommandResult(
            exitCode: 1,
            stdout: "IP 81.6.41.187.41234 > 198.51.100.23.51820: UDP, length 12\n"
        ))
        let result = PublicEndpointProbe(runner: runner).probePublicReachability(
            publicIP: "198.51.100.23", port: 51820, interface: "en0"
        )
        XCTAssertFalse(result.reachable)
        XCTAssertTrue(runner.didRun("/bin/sh", containing: "dst host 198.51.100.23"))
    }

    func testReachabilityProbeRejectsInvalidParameters() {
        let runner = FakeCommandRunner()
        let probe = PublicEndpointProbe(runner: runner)
        XCTAssertFalse(probe.probePublicReachability(publicIP: "192.168.1.5", port: 51820, interface: "en0").reachable)
        XCTAssertFalse(probe.probePublicReachability(publicIP: "198.51.100.23", port: 51820, interface: "en0; rm -rf /").reachable)
        XCTAssertFalse(probe.probePublicReachability(
            publicIP: "198.51.100.23",
            port: 51820,
            interface: "en0",
            localIP: "192.168.50.10; rm -rf /"
        ).reachable)
        XCTAssertTrue(runner.invocations.isEmpty)
    }
}
