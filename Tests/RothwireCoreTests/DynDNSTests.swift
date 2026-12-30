import XCTest
@testable import RothwireCore

final class DynDNSTests: XCTestCase {
    private func validSettings() -> DynDNSSettings {
        DynDNSSettings(
            enabled: true,
            updateURL: "https://dyn.example.test/nic/update",
            username: "alice",
            password: "s3cret\"pw\\",
            hostname: "mac.example.test"
        )
    }

    func testValidationRules() {
        XCTAssertNil(validSettings().validationError)
        var empty = validSettings()
        empty.updateURL = ""
        XCTAssertNotNil(empty.validationError)
        var badScheme = validSettings()
        badScheme.updateURL = "ftp://dyn.example.test/update"
        XCTAssertNotNil(badScheme.validationError)
        var noHost = validSettings()
        noHost.hostname = ""
        XCTAssertNotNil(noHost.validationError)
        var badHost = validSettings()
        badHost.hostname = "not a host"
        XCTAssertNotNil(badHost.validationError)
        var disabled = DynDNSSettings(enabled: false)
        XCTAssertNil(disabled.validationError)
        disabled.enabled = true
        XCTAssertNotNil(disabled.validationError)
    }

    func testEndpointResolutionPrefersDynDNSHostname() {
        var settings = WireGuardSettings(privateKey: WireGuardKey.generatePrivateKey(), endpoint: "manual.example.test")
        let dyn = validSettings()
        let resolved = WireGuardConfig.resolveEndpoint(
            settings: settings, publicIP: "198.51.100.23", localIP: "192.168.1.10", publicReachable: true, dynDNS: dyn
        )
        XCTAssertEqual(resolved.source, .dyndns)
        XCTAssertEqual(resolved.host, "mac.example.test")
        XCTAssertEqual(resolved.port, 51820)

        var off = dyn
        off.enabled = false
        let manual = WireGuardConfig.resolveEndpoint(
            settings: settings, publicIP: "198.51.100.23", localIP: "192.168.1.10", publicReachable: true, dynDNS: off
        )
        XCTAssertEqual(manual.source, .manual)

        settings.endpoint = ""
        let publicFallback = WireGuardConfig.resolveEndpoint(
            settings: settings, publicIP: "198.51.100.23", localIP: "192.168.1.10", publicReachable: true, dynDNS: off
        )
        XCTAssertEqual(publicFallback.source, .publicIP)

        var state = makeTestState(users: ["alice"])
        state.wireguard = settings
        state.dynDNS = dyn
        let conf = WireGuardConfig.renderClientConf(state, peer: state.peers[0])
        XCTAssertTrue(conf.contains("Endpoint = mac.example.test:51820"))
        XCTAssertTrue(conf.contains("DynDNS-Hostname"))
    }

    func testUpdaterUsesDynDNS2QueryAndHidesCredentialsFromArguments() {
        let runner = FakeCommandRunner()
        runner.stub("/usr/bin/curl", result: CommandResult(exitCode: 0, stdout: "good 198.51.100.23\n"))
        let result = DynDNSUpdater(runner: runner).update(settings: validSettings(), ip: "198.51.100.23")
        XCTAssertTrue(result.ok)
        let invocation = runner.invocations.last ?? ""
        XCTAssertTrue(invocation.contains("-K -"))
        XCTAssertTrue(invocation.contains("--data-urlencode hostname=mac.example.test"))
        XCTAssertTrue(invocation.contains("--data-urlencode myip=198.51.100.23"))
        XCTAssertFalse(invocation.contains("s3cret"), "Passwort darf nicht in den Argumenten stehen")
        let input = runner.recordedInput(for: "/usr/bin/curl") ?? ""
        XCTAssertTrue(input.contains("url = \"https://dyn.example.test/nic/update\""))
        XCTAssertTrue(input.contains("user = \"alice:s3cret\\\"pw\\\\\""), input)
    }

    func testUpdaterReplacesPlaceholders() {
        let runner = FakeCommandRunner()
        runner.stub("/usr/bin/curl", result: CommandResult(exitCode: 0, stdout: "OK\n"))
        var settings = validSettings()
        settings.updateURL = "https://dyn.example.test/update?h={hostname}&ip={ip}&token=abc"
        let result = DynDNSUpdater(runner: runner).update(settings: settings, ip: "203.0.113.7")
        XCTAssertTrue(result.ok)
        let invocation = runner.invocations.last ?? ""
        XCTAssertFalse(invocation.contains("--data-urlencode"))
        let input = runner.recordedInput(for: "/usr/bin/curl") ?? ""
        XCTAssertTrue(input.contains("h=mac.example.test&ip=203.0.113.7&token=abc"))
        XCTAssertTrue(input.contains("user = \"alice:"))
    }

    func testUpdaterDetectsProviderErrors() {
        let auth = FakeCommandRunner()
        auth.stub("/usr/bin/curl", result: CommandResult(exitCode: 0, stdout: "badauth\n"))
        let authResult = DynDNSUpdater(runner: auth).update(settings: validSettings(), ip: "198.51.100.23")
        XCTAssertFalse(authResult.ok)
        XCTAssertTrue(authResult.message.contains("badauth"))

        let ko = FakeCommandRunner()
        ko.stub("/usr/bin/curl", result: CommandResult(exitCode: 0, stdout: "KO\n"))
        XCTAssertFalse(DynDNSUpdater(runner: ko).update(settings: validSettings(), ip: "198.51.100.23").ok)

        let http = FakeCommandRunner()
        http.stub("/usr/bin/curl", result: CommandResult(exitCode: 22, stderr: "The requested URL returned error: 401"))
        let httpResult = DynDNSUpdater(runner: http).update(settings: validSettings(), ip: "198.51.100.23")
        XCTAssertFalse(httpResult.ok)
        XCTAssertTrue(httpResult.message.contains("401") || httpResult.message.contains("Exit 22"))
    }

    func testDynDNSChecks() {
        var state = makeTestState(features: FeatureFlags(wireguard: true), users: ["alice"])
        state.wireguard.endpoint = ""
        state.dynDNS = validSettings()
        let system = makeHealthySystem(state: state)
        let evaluator = CheckEvaluator(paths: system.paths)
        let info = EndpointInfo(publicIP: "198.51.100.23", localIP: "192.168.1.10", interface: "en0",
                                publicReachable: true, detail: nil, checkedAt: Date(), port: 51820)

        let pending = evaluator.evaluate(state: state, runner: system.runner, runtime: system.runtime,
                                         endpoint: info, dyndns: nil, isRoot: false)
        byID(pending) { id in
            XCTAssertEqual(id["dyndns.config"]?.state, .ok)
            XCTAssertEqual(id["dyndns.config"]?.category, "DynDNS")
            XCTAssertNil(id["dyndns.config"]?.feature)
            XCTAssertEqual(id["dyndns.config"]?.actual, "mac.example.test über dyn.example.test")
            XCTAssertEqual(id["dyndns.update"]?.state, .info)
            XCTAssertEqual(id["wg.endpoint"]?.state, .ok)
            XCTAssertTrue(id["wg.endpoint"]?.actual.contains("mac.example.test:51820 (DynDNS)") ?? false)
        }

        let okStatus = DynDNSStatus(hostname: "mac.example.test", ip: "198.51.100.23", ok: true, message: "good")
        let okResults = evaluator.evaluate(state: state, runner: system.runner, runtime: system.runtime,
                                           endpoint: info, dyndns: okStatus, isRoot: false)
        byID(okResults) { id in
            XCTAssertEqual(id["dyndns.update"]?.state, .ok)
            XCTAssertTrue(id["dyndns.update"]?.actual.contains("198.51.100.23") ?? false)
            XCTAssertFalse(id["dyndns.update"]?.actual.contains("s3cret") ?? true)
        }

        let failedStatus = DynDNSStatus(hostname: "mac.example.test", ip: "198.51.100.23", ok: false, message: "badauth")
        let failedResults = evaluator.evaluate(state: state, runner: system.runner, runtime: system.runtime,
                                               endpoint: info, dyndns: failedStatus, isRoot: false)
        byID(failedResults) { id in
            XCTAssertEqual(id["dyndns.update"]?.state, .error)
            XCTAssertTrue(id["dyndns.update"]?.actual.contains("badauth") ?? false)
        }

        var disabled = state
        disabled.dynDNS.enabled = false
        let disabledResults = evaluator.evaluate(state: disabled, runner: system.runner, runtime: system.runtime,
                                                 endpoint: info, dyndns: nil, isRoot: false)
        XCTAssertNil(disabledResults.first { $0.id.hasPrefix("dyndns.") })
    }

    func testEnginePerformsDynDNSUpdateWhenPublicIPKnown() throws {
        let paths = makeTempPaths()
        let runner = FakeCommandRunner()
        var state = makeTestState(features: FeatureFlags(wireguard: true), users: ["alice"])
        state.wireguard.endpoint = ""
        state.dynDNS = DynDNSSettings(
            enabled: true,
            updateURL: "https://dyn.example.test/nic/update",
            username: "alice",
            password: "secret-pw",
            hostname: "mac.example.test"
        )
        try StateStore(paths: paths).save(state)

        runner.stubOutput("/sbin/route", ["-n", "get", "default"], "   interface: en0\n")
        runner.stubOutput("/usr/sbin/ipconfig", ["getifaddr", "en0"], "192.168.1.10\n")
        runner.stub(match: { exec, args in
            exec == "/usr/bin/curl" && args.contains("https://api.ipify.org")
        }, result: CommandResult(exitCode: 0, stdout: "198.51.100.23\n"))
        runner.stub(match: { exec, args in
            exec == "/usr/bin/curl" && !args.contains("https://api.ipify.org")
        }, result: CommandResult(exitCode: 0, stdout: "good 198.51.100.23\n"))
        runner.stub("/bin/sh", result: CommandResult(exitCode: 0, stdout: "IP 81.6.41.187.41234 > 198.51.100.23.51820: UDP, length 12\n"))

        let engine = DaemonEngine(paths: paths, runner: runner, checkInterval: 1)
        var tickNow = Date()
        var status: StatusSnapshot?
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            engine.tick(now: tickNow)
            status = StatusStore(paths: paths).load()
            if status?.dyndns?.ok == true, status?.check(id: "dyndns.update")?.state == .ok {
                break
            }
            usleep(20_000)
            tickNow = tickNow.addingTimeInterval(1.1)
        }
        let final = try XCTUnwrap(status)
        XCTAssertEqual(final.dyndns?.hostname, "mac.example.test")
        XCTAssertEqual(final.dyndns?.ip, "198.51.100.23")
        XCTAssertEqual(final.dyndns?.ok, true)
        XCTAssertEqual(final.check(id: "dyndns.config")?.state, .ok)
        XCTAssertEqual(final.check(id: "dyndns.update")?.state, .ok)
        XCTAssertTrue(final.check(id: "wg.endpoint")?.actual.contains("mac.example.test:51820 (DynDNS)") ?? false)
        XCTAssertTrue(final.recentEvents.contains { $0.message.contains("DynDNS aktualisiert: mac.example.test → 198.51.100.23") },
                      "\(final.recentEvents.map(\.message))")
        // Credentials never show up in the published status.
        let statusText = String(decoding: try Data(contentsOf: paths.statusFileURL), as: UTF8.self)
        XCTAssertFalse(statusText.contains("secret-pw"))
    }

    private func byID(_ results: [CheckResult], _ body: ([String: CheckResult]) -> Void) {
        var map: [String: CheckResult] = [:]
        for result in results { map[result.id] = result }
        body(map)
    }
}
