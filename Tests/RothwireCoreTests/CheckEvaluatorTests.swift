import XCTest
@testable import RothwireCore

struct HealthySystem {
    let runner: FakeCommandRunner
    let runtime: WireGuardRuntime
    let state: DesiredState
    let paths: RothwirePaths
}

func makeHealthySystem(state initial: DesiredState = makeTestState()) -> HealthySystem {
    let paths = makeTempPaths()
    let state = initial
    let runner = FakeCommandRunner()
    let fm = FileManager.default

    // Managed files in the temporary paths.
    writeFile(paths.sshMainConfigURL, "Include /etc/ssh/sshd_config.d/*\n")
    writeFile(paths.sshDropInURL, SystemToolkit.renderSSHDDropIn(users: state.users))
    writeFile(paths.wireguardConfigURL, WireGuardConfig.renderServerConf(state), mode: 0o600)
    try? fm.createDirectory(at: paths.toolsDirectory, withIntermediateDirectories: true)
    for name in ["wireguard-go", "wg"] {
        writeFile(paths.toolsDirectory.appendingPathComponent(name), "#!/bin/sh\nexit 0\n", mode: 0o755)
    }

    // Per-user home directories with SSH keys.
    let base = paths.stateDirectory.deletingLastPathComponent()
    let uid = String(getuid())

    // OpenCode background service of the state-owning user.
    writeFile(OpenCode.launchAgentURL(home: base), "<plist/>")
    runner.stub("/usr/bin/dscl", result: CommandResult(exitCode: 1, stderr: "not found"))
    for (index, user) in state.users.enumerated() {
        let home = base.appendingPathComponent("home-\(user)", isDirectory: true)
        let ssh = home.appendingPathComponent(".ssh", isDirectory: true)
        try? fm.createDirectory(at: ssh, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ssh.path)
        writeFile(ssh.appendingPathComponent("authorized_keys"),
                  "ssh-mldsa44-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITest\(index) \(user)@test\n", mode: 0o600)
        runner.stub("/usr/bin/dscl", [".", "-read", "/Users/\(user)", "NFSHomeDirectory"],
                    result: CommandResult(exitCode: 0, stdout: "NFSHomeDirectory: \(home.path)\n"))
        runner.stub("/usr/bin/id", ["-u", user], result: CommandResult(exitCode: 0, stdout: uid + "\n"))
        runner.stub("/usr/bin/id", ["-Gn", user], result: CommandResult(exitCode: 0, stdout: "staff com.apple.access_screensharing\n"))
    }
    runner.stub("/usr/bin/dscl", [".", "-read", "/Groups/com.apple.access_screensharing", "RecordName"],
                result: CommandResult(exitCode: 0, stdout: "RecordName: com.apple.access_screensharing\n"))
    runner.stubOutput("/usr/bin/dscl", [".", "-read", "/Groups/com.apple.access_screensharing", "GroupMembership"],
                      "GroupMembership: \(state.users.joined(separator: " "))\n")

    runner.stub("/bin/launchctl", result: CommandResult(exitCode: 0))
    runner.stubOutput("/bin/launchctl", ["print-disabled", "system"],
                      "\"com.apple.screensharing\" => enabled\n\"com.openssh.sshd\" => enabled\n")
    runner.stubOutput("/bin/launchctl", ["list"], "PID\tStatus\tLabel\n123\t0\tdev.r0the.rothwire.serverd\n")

    let lsofHeader = "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\n"
    runner.stubOutput("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"],
                      lsofHeader + "sshd 100 root 5u IPv4 0x1 0t0 TCP *:22 (LISTEN)\nlaunchd 1 root 6u IPv6 0x2 0t0 TCP *:5900 (LISTEN)\nopencode 300 " + NSUserName() + " 8u IPv4 0x4 0t0 TCP 10.77.0.1:49374 (LISTEN)\n")
    runner.stubOutput("/usr/sbin/lsof", ["-nP", "-iUDP"],
                      lsofHeader + "wireguard-go 200 root 7u IPv4 0x3 0t0 UDP *:51820\n")
    runner.stub("/usr/bin/nc", result: CommandResult(exitCode: 1))
    runner.stub("/usr/bin/pgrep", result: CommandResult(exitCode: 1))
    runner.stub("/usr/bin/pgrep", ["-x", "screensharingd"], result: CommandResult(exitCode: 0, stdout: "123\n"))
    runner.stubOutput("/bin/launchctl", ["print", "gui/\(uid)/\(OpenCode.serviceLabel)"], "state = running\n")
    runner.stubOutput("/usr/bin/pgrep", ["-u", uid, "-f", OpenCode.processPattern], "4321\n")
    runner.stubOutput("/usr/bin/env", ["opencode", "--version"], "v2.7.0\n")
    runner.stubOutput("/usr/bin/curl", ["-fsS", "-m", "5", OpenCode.latestVersionURL],
                      #"{"name":"cli","distribution":"npm","version":"2.7.0"}"#)
    runner.stubOutput("/usr/sbin/sshd", ["-T", "-f", paths.sshMainConfigURL.path],
                      "passwordauthentication no\nkbdinteractiveauthentication no\npubkeyauthentication yes\npermitrootlogin no\nallowusers \(state.users.joined(separator: " "))\n")
    runner.stubOutput("/usr/bin/pmset", ["-g", "custom"], "AC Power:\n sleep 0\n womp 1\n autorestart 1\n displaysleep 10\n")
    runner.stubOutput("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], "Firewall is enabled. (State = 1)\n")
    runner.stubOutput("/usr/bin/fdesetup", ["status"], "FileVault is Off.\n")
    runner.stubOutput("/usr/bin/defaults", ["export", "/Library/Preferences/com.apple.SoftwareUpdate", "-"], """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict><key>AutomaticallyInstallMacOSUpdates</key><true/><key>CriticalUpdateInstall</key><true/></dict></plist>
    """)
    runner.stubOutput("/usr/sbin/system_profiler", ["SPDisplaysDataType"], "Displays:\n      Resolution: 3840 x 2160\n")
    runner.stubOutput("/sbin/ifconfig", ["utun9"], "utun9: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1420\n\tinet 10.77.0.1 --> 10.77.0.1 netmask 0xffffff00\n")
    runner.stubOutput("/bin/ps", ["-axo", "pid=,command="], "")

    let peer = state.peers.first!
    let runtime = WireGuardRuntime(
        interface: "utun9",
        listenPort: 51820,
        publicKey: "c2VydmVy",
        peers: [
            PeerRuntime(
                publicKey: peer.publicKey,
                endpoint: "203.0.113.5:51820",
                allowedIPs: "10.77.0.2/32",
                latestHandshake: Date().addingTimeInterval(-30),
                rxBytes: 4096,
                txBytes: 8192
            )
        ]
    )
    return HealthySystem(runner: runner, runtime: runtime, state: state, paths: paths)
}

final class CheckEvaluatorTests: XCTestCase {
    func testHealthySystemHasNoErrorsOrWarnings() {
        let system = makeHealthySystem()
        let evaluator = CheckEvaluator(paths: system.paths)
        let results = evaluator.evaluate(state: system.state, runner: system.runner, runtime: system.runtime, isRoot: false)
        let problems = results.filter { $0.state != .ok && $0.state != .info }
        XCTAssertTrue(problems.isEmpty, "Unerwartete Probleme: \(problems.map { "\($0.id)=\($0.state.rawValue): \($0.actual)" }.joined(separator: " | "))")
        let ids = Set(results.map(\.id))
        for expected in ["ssh.include", "ssh.service", "ssh.config", "ssh.effective", "ssh.user.alice", "ssh.user.bob",
                         "vnc.service", "vnc.listen", "vnc.users", "vnc.display",
                         "wg.tools", "wg.interface", "wg.config", "wg.port", "wg.endpoint",
                         "opencode.launchagent", "opencode.service", "opencode.process", "opencode.port", "opencode.version",
                         "macos.sleep", "macos.autorestart", "macos.womp", "macos.firewall", "macos.filevault", "macos.updates",
                         "system.conflict.services", "system.conflict.wireguard"] {
            XCTAssertTrue(ids.contains(expected), "Check fehlt: \(expected)")
        }
        XCTAssertEqual(results.first { $0.id == "ssh.service" }?.state, .ok)
        XCTAssertEqual(results.first { $0.id == "wg.interface" }?.state, .ok)
        XCTAssertEqual(results.first { $0.id == "vnc.users" }?.state, .ok)
        XCTAssertEqual(results.first { $0.id == "macos.filevault" }?.state, .ok)
        XCTAssertEqual(results.first { $0.id.hasPrefix("wg.peer.") }?.state, .ok)
        XCTAssertEqual(results.first { $0.id.hasPrefix("wg.peer.") }?.title, "Client iPhone")
        XCTAssertEqual(results.first { $0.id == "opencode.service" }?.state, .ok)
        XCTAssertEqual(results.first { $0.id == "opencode.port" }?.state, .ok)
    }

    func testVNCAclDetectsExtraMembers() {
        let system = makeHealthySystem()
        system.runner.stubOutput("/usr/bin/dscl", [".", "-read", "/Groups/com.apple.access_screensharing", "GroupMembership"],
                                  "GroupMembership: alice bob charlie\n")
        let results = CheckEvaluator(paths: system.paths).evaluate(
            state: system.state, runner: system.runner, runtime: system.runtime, isRoot: false
        )
        XCTAssertEqual(results.first { $0.id == "vnc.users" }?.state, .error)
        XCTAssertTrue(results.first { $0.id == "vnc.users" }?.actual.contains("charlie") == true)
    }

    func testVNCAclMissingGroupIsError() {
        let system = makeHealthySystem()
        system.runner.stub("/usr/bin/dscl", [".", "-read", "/Groups/com.apple.access_screensharing", "RecordName"],
                           result: CommandResult(exitCode: 1, stderr: "not found"))
        let results = CheckEvaluator(paths: system.paths).evaluate(
            state: system.state, runner: system.runner, runtime: system.runtime, isRoot: false
        )
        XCTAssertEqual(results.first { $0.id == "vnc.users" }?.state, .error)
    }

    func testOpenCodeMonitoringDetectsStoppedService() {
        let system = makeHealthySystem()
        let uid = String(getuid())
        system.runner.stub("/bin/launchctl", ["print", "gui/\(uid)/\(OpenCode.serviceLabel)"],
                           result: CommandResult(exitCode: 113, stderr: "Could not find service"))
        system.runner.stub("/usr/bin/pgrep", ["-u", uid, "-f", OpenCode.processPattern],
                           result: CommandResult(exitCode: 1))
        system.runner.stubOutput("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"],
                                 "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\nsshd 100 root 5u IPv4 0x1 0t0 TCP *:22 (LISTEN)\n")
        let evaluator = CheckEvaluator(paths: system.paths)
        let results = evaluator.evaluate(state: system.state, runner: system.runner, runtime: system.runtime, isRoot: false)
        byID(results) { id in
            XCTAssertEqual(id["opencode.launchagent"]?.state, .ok)
            XCTAssertEqual(id["opencode.service"]?.state, .error)
            XCTAssertEqual(id["opencode.service"]?.actual, "nicht geladen")
            XCTAssertEqual(id["opencode.process"]?.state, .error)
            XCTAssertEqual(id["opencode.port"]?.state, .error)
            XCTAssertTrue(id["opencode.port"]?.actual.contains("49374") ?? false)
            XCTAssertEqual(id["opencode.port"]?.canFix, false)
        }
    }

    func testOpenCodeVersionCheckWarnsWhenUpdateIsAvailable() {
        let system = makeHealthySystem()
        system.runner.stubOutput("/usr/bin/env", ["opencode", "--version"], "v2.5.1\n")
        system.runner.stubOutput("/usr/bin/curl", ["-fsS", "-m", "5", OpenCode.latestVersionURL],
                          #"{"name":"cli","distribution":"npm","version":"2.7.0"}"#)
        let evaluator = CheckEvaluator(paths: system.paths)
        let results = evaluator.evaluate(state: system.state, runner: system.runner, runtime: system.runtime, isRoot: false)
        let version = results.first { $0.id == "opencode.version" }
        XCTAssertEqual(version?.state, .warning)
        XCTAssertEqual(version?.actual, "installiert 2.5.1, online 2.7.0")
        XCTAssertTrue(version?.hint?.contains("2.7.0") == true)
    }

    func testDetectsDriftAndBrokenSettings() {
        let system = makeHealthySystem()
        let runner = system.runner
        runner.stubOutput("/usr/sbin/sshd", ["-T", "-f", system.paths.sshMainConfigURL.path],
                          "passwordauthentication yes\nkbdinteractiveauthentication no\npubkeyauthentication yes\npermitrootlogin yes\nallowusers alice\n")
        runner.stubOutput("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"],
                          "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\nlaunchd 1 root 6u IPv6 0x2 0t0 TCP *:5900 (LISTEN)\n")
        runner.stubOutput("/bin/launchctl", ["print-disabled", "system"],
                          "\"com.apple.screensharing\" => enabled\n\"com.openssh.sshd\" => disabled\n")
        runner.stubOutput("/usr/bin/pmset", ["-g", "custom"], "AC Power:\n sleep 1\n womp 0\n autorestart 0\n")
        runner.stubOutput("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], "Firewall is disabled. (State = 0)\n")
        runner.stubOutput("/usr/bin/fdesetup", ["status"], "FileVault is On.\n")
        writeFile(system.paths.sshDropInURL, "AllowUsers alice\n")

        let evaluator = CheckEvaluator(paths: system.paths)
        let results = evaluator.evaluate(state: system.state, runner: runner, runtime: system.runtime, isRoot: false)
        byID(results) { id in
            XCTAssertEqual(id["ssh.config"]?.state, .error)
            XCTAssertEqual(id["ssh.config"]?.canFix, true)
            XCTAssertEqual(id["ssh.effective"]?.state, .error)
            XCTAssertTrue(id["ssh.effective"]?.actual.contains("PasswordAuthentication yes") ?? false)
            XCTAssertEqual(id["ssh.effective"]?.canFix, true)
            XCTAssertEqual(id["ssh.service"]?.state, .error)
            XCTAssertEqual(id["ssh.service"]?.canFix, true)
            XCTAssertEqual(id["macos.sleep"]?.state, .error)
            XCTAssertEqual(id["macos.autorestart"]?.state, .warning)
            XCTAssertEqual(id["macos.firewall"]?.state, .warning)
            XCTAssertEqual(id["macos.filevault"]?.state, .warning)
        }
    }

    func testDisabledFeaturesKeepServiceChecksActive() {
        let system = makeHealthySystem(state: makeTestState(features: FeatureFlags()))
        let evaluator = CheckEvaluator(paths: system.paths)
        let results = evaluator.evaluate(state: system.state, runner: system.runner, runtime: nil, isRoot: false)
        byID(results) { id in
            XCTAssertEqual(id["ssh.service"]?.state, .error)
            XCTAssertEqual(id["ssh.service"]?.desired, "deaktiviert, Port 22 geschlossen")
            XCTAssertEqual(id["vnc.service"]?.state, .error)
            XCTAssertEqual(id["vnc.listen"]?.state, .error)
            XCTAssertEqual(id["ssh.config"]?.state, .disabled)
            XCTAssertEqual(id["vnc.users"]?.state, .disabled)
            XCTAssertEqual(id["wg.tools"]?.state, .disabled)
            XCTAssertEqual(id["opencode.service"]?.state, .disabled)
            XCTAssertEqual(id["opencode.version"]?.state, .disabled)
        }
        XCTAssertFalse(system.runner.didRun("/usr/bin/env", containing: "opencode --version"))
        XCTAssertFalse(system.runner.didRun("/usr/bin/curl", containing: OpenCode.latestVersionURL))
        XCTAssertEqual(results.first { $0.id == "macos.sleep" }?.state, .disabled)
        XCTAssertEqual(results.first { $0.id == "system.conflict.services" }?.state, .disabled)
        XCTAssertEqual(results.first { $0.id == "system.conflict.services" }?.feature, .wireguard)
    }

    func testPureServerModeControlsSleepAndFileVaultChecks() {
        let system = makeHealthySystem(state: makeTestState(features: FeatureFlags(ssh: true), users: ["alice"]))
        system.runner.stubOutput("/usr/bin/pmset", ["-g", "custom"], "AC Power:\n sleep 1\n womp 0\n autorestart 0\n")
        system.runner.stubOutput("/usr/bin/fdesetup", ["status"], "FileVault is On.\n")
        let evaluator = CheckEvaluator(paths: system.paths)

        var state = system.state
        state.pureServerMode = false
        var results = evaluator.evaluate(state: state, runner: system.runner, runtime: system.runtime, isRoot: false)
        XCTAssertNil(results.first { $0.id == "macos.sleep" })
        XCTAssertNil(results.first { $0.id == "macos.filevault" })
        XCTAssertNotNil(results.first { $0.id == "macos.autorestart" })

        state.pureServerMode = true
        results = evaluator.evaluate(state: state, runner: system.runner, runtime: system.runtime, isRoot: false)
        XCTAssertEqual(results.first { $0.id == "macos.sleep" }?.state, .error)
        XCTAssertEqual(results.first { $0.id == "macos.filevault" }?.state, .warning)
    }

    func testDisabledSSHAndVNCAreHealthyWhenServicesAndPortsAreOff() {
        let system = makeHealthySystem(state: makeTestState(features: FeatureFlags()))
        system.runner.stubOutput("/bin/launchctl", ["print-disabled", "system"],
                          "\"com.apple.screensharing\" => disabled\n\"com.openssh.sshd\" => disabled\n")
        system.runner.stubOutput("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"],
                          "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\n")
        let evaluator = CheckEvaluator(paths: system.paths)
        let results = evaluator.evaluate(state: system.state, runner: system.runner, runtime: nil, isRoot: false)
        byID(results) { id in
            XCTAssertEqual(id["ssh.service"]?.state, .ok)
            XCTAssertEqual(id["ssh.service"]?.actual, "deaktiviert, Port 22 geschlossen")
            XCTAssertEqual(id["ssh.service"]?.canFix, false)
            XCTAssertEqual(id["vnc.service"]?.state, .ok)
            XCTAssertEqual(id["vnc.listen"]?.state, .ok)
            XCTAssertEqual(id["vnc.listen"]?.actual, "Port 5900 geschlossen")
            XCTAssertEqual(id["vnc.listen"]?.canFix, false)
        }
    }

    func testDisabledSSHAndVNCReportOpenPortsIndependently() {
        let system = makeHealthySystem(state: makeTestState(features: FeatureFlags()))
        system.runner.stubOutput("/bin/launchctl", ["print-disabled", "system"],
                          "\"com.apple.screensharing\" => disabled\n\"com.openssh.sshd\" => disabled\n")
        let evaluator = CheckEvaluator(paths: system.paths)
        let results = evaluator.evaluate(state: system.state, runner: system.runner, runtime: nil, isRoot: false)
        byID(results) { id in
            XCTAssertEqual(id["ssh.service"]?.state, .error)
            XCTAssertEqual(id["ssh.service"]?.actual, "Port 22 lauscht")
            XCTAssertEqual(id["vnc.service"]?.state, .ok)
            XCTAssertEqual(id["vnc.listen"]?.state, .error)
            XCTAssertEqual(id["vnc.listen"]?.actual, "Port 5900 lauscht")
        }
    }

    func testFeatureChangePreviewUpdatesOnlyDesiredStates() {
        let system = makeHealthySystem()
        let checks = CheckEvaluator(paths: system.paths).evaluate(
            state: system.state,
            runner: system.runner,
            runtime: system.runtime,
            isRoot: false
        )
        let originalService = checks.first { $0.id == "vnc.service" }
        let originalListen = checks.first { $0.id == "vnc.listen" }
        let originalUsers = checks.first { $0.id == "vnc.users" }

        let disabled = CheckEvaluator.previewFeatureState(checks: checks, feature: .vnc, enabled: false)
        byID(disabled) { id in
            XCTAssertEqual(id["vnc.service"]?.desired, "deaktiviert")
            XCTAssertEqual(id["vnc.service"]?.state, originalService?.state)
            XCTAssertEqual(id["vnc.service"]?.actual, originalService?.actual)
            XCTAssertEqual(id["vnc.service"]?.hint, originalService?.hint)
            XCTAssertEqual(id["vnc.service"]?.canFix, originalService?.canFix)
            XCTAssertEqual(id["vnc.listen"]?.desired, "Port 5900 geschlossen")
            XCTAssertEqual(id["vnc.listen"]?.state, originalListen?.state)
            XCTAssertEqual(id["vnc.listen"]?.actual, originalListen?.actual)
            XCTAssertEqual(id["vnc.users"]?.state, originalUsers?.state)
            XCTAssertEqual(id["vnc.users"]?.actual, originalUsers?.actual)
        }

        let enabled = CheckEvaluator.previewFeatureState(checks: disabled, feature: .vnc, enabled: true)
        byID(enabled) { id in
            XCTAssertEqual(id["vnc.service"]?.desired, "Dienst aktiviert")
            XCTAssertEqual(id["vnc.listen"]?.desired, "Port 5900 lauscht")
            XCTAssertEqual(id["vnc.users"]?.state, originalUsers?.state)
            XCTAssertEqual(id["vnc.users"]?.actual, originalUsers?.actual)
            XCTAssertNotEqual(id["vnc.users"]?.actual, "noch nicht geprüft")
        }
    }

    func testDesiredFeatureStateLeavesActualStateUntouched() {
        let check = CheckResult(
            id: "vnc.service",
            category: "VNC",
            title: "Bildschirmfreigabe",
            feature: .vnc,
            state: .disabled,
            desired: "deaktiviert",
            actual: "Feature ist aus"
        )
        let result = CheckEvaluator.desiredFeatureState(
            checks: [check],
            feature: .vnc,
            enabled: true
        )
        XCTAssertEqual(result[0].desired, "Dienst aktiviert")
        XCTAssertEqual(result[0].state, .disabled)
        XCTAssertEqual(result[0].actual, "Feature ist aus")
    }

    func testWireGuardTunnelDown() {
        let system = makeHealthySystem(state: makeTestState(features: FeatureFlags(wireguard: true)))
        system.runner.stubOutput("/usr/sbin/lsof", ["-nP", "-iUDP"],
                                 "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\nmdns 1 root 5u IPv4 0x1 0t0 UDP *:5353\n")
        let evaluator = CheckEvaluator(paths: system.paths)
        let results = evaluator.evaluate(state: system.state, runner: system.runner, runtime: nil,
                                         wireguardLastError: "ifconfig fehlgeschlagen", isRoot: true)
        byID(results) { id in
            XCTAssertEqual(id["wg.interface"]?.state, .error)
            XCTAssertEqual(id["wg.interface"]?.canFix, true)
            XCTAssertTrue(id["wg.interface"]?.hint?.contains("ifconfig fehlgeschlagen") ?? false)
            XCTAssertEqual(id["wg.port"]?.state, .error)
            let peer = id.first { $0.key.hasPrefix("wg.peer.") }?.value
            XCTAssertEqual(peer?.state, .info)
            XCTAssertEqual(peer?.actual, "Tunnel nicht aktiv")
            XCTAssertEqual(id["wg.endpoint"]?.state, .ok)
        }
    }

    func testMissingEndpointAndExpiredPeer() {
        var state = makeTestState(features: FeatureFlags(wireguard: true))
        state.wireguard.endpoint = ""
        let system = makeHealthySystem(state: state)
        var runtime = system.runtime
        runtime.peers[0].latestHandshake = Date().addingTimeInterval(-3600)
        let evaluator = CheckEvaluator(paths: system.paths)
        let results = evaluator.evaluate(state: state, runner: system.runner, runtime: runtime, isRoot: false)
        byID(results) { id in
            XCTAssertEqual(id["wg.endpoint"]?.state, .warning)
            let peer = id.first { $0.key.hasPrefix("wg.peer.") }?.value
            XCTAssertEqual(peer?.state, .info)
            XCTAssertTrue(peer?.actual.contains("nicht verbunden") ?? false)
        }
    }

    func testPublicEndpointChecksUsePublicIPWhenReachable() {
        var state = makeTestState(features: FeatureFlags(wireguard: true), users: ["alice"])
        state.wireguard.endpoint = ""
        let system = makeHealthySystem(state: state)
        let evaluator = CheckEvaluator(paths: system.paths)
        let info = EndpointInfo(publicIP: "198.51.100.23", localIP: "192.168.50.10", interface: "en0",
                                publicReachable: true, detail: "UDP-Probe von außen empfangen", checkedAt: Date(), port: 51820)
        let results = evaluator.evaluate(state: state, runner: system.runner, runtime: system.runtime,
                                         endpoint: info, isRoot: false)
        byID(results) { id in
            XCTAssertEqual(id["wg.publicip"]?.state, .ok)
            XCTAssertEqual(id["wg.publicip"]?.actual, "198.51.100.23")
            XCTAssertEqual(id["wg.endpoint.reachable"]?.state, .ok)
            XCTAssertEqual(id["wg.endpoint"]?.state, .ok)
            XCTAssertTrue(id["wg.endpoint"]?.actual.contains("198.51.100.23:51820 (öffentliche IP)") ?? false)
        }

        let blocked = EndpointInfo(publicIP: "198.51.100.23", localIP: "192.168.50.10", interface: "en0",
                                   publicReachable: false, detail: "keine UDP-Probe auf Port 51820 empfangen",
                                   checkedAt: Date(), port: 51820)
        let blockedResults = evaluator.evaluate(state: state, runner: system.runner, runtime: system.runtime,
                                                endpoint: blocked, isRoot: false)
        byID(blockedResults) { id in
            XCTAssertEqual(id["wg.endpoint.reachable"]?.state, .warning)
            XCTAssertEqual(id["wg.endpoint.reachable"]?.canFix, false)
            XCTAssertTrue(id["wg.endpoint.reachable"]?.hint?.contains("Portfreigabe UDP 51820 im Router auf 192.168.50.10") ?? false)
            XCTAssertEqual(id["wg.endpoint"]?.state, .info)
            XCTAssertTrue(id["wg.endpoint"]?.actual.contains("192.168.50.10:51820 (lokale IP)") ?? false)
        }

        // Without probe results the checks are informative, the fallback stays.
        let resultsWithoutInfo = evaluator.evaluate(state: state, runner: system.runner, runtime: system.runtime, isRoot: false)
        byID(resultsWithoutInfo) { id in
            XCTAssertEqual(id["wg.publicip"]?.state, .info)
            XCTAssertEqual(id["wg.endpoint.reachable"]?.state, .info)
            XCTAssertEqual(id["wg.endpoint"]?.state, .warning)
        }
    }

    func testConflictChecksWarnAboutForeignInstallations() {
        let system = makeHealthySystem(state: makeTestState(features: FeatureFlags(wireguard: true)))
        system.runner.stubOutput("/bin/launchctl", ["list"],
                                 "PID\tStatus\tLabel\n123\t0\tdev.r0the.rothwire.serverd\n-\t0\tdev.example.wireguard-helper\n-\t0\tlocal.sshd.wireguard\n")
        system.runner.stubOutput("/bin/ps", ["-axo", "pid=,command="],
                                 "345 /Library/PrivilegedHelperTools/other/wireguard-go utun\n")
        writeFile(system.paths.runDirectory.appendingPathComponent("utun5.sock"), "")
        let evaluator = CheckEvaluator(paths: system.paths)
        let results = evaluator.evaluate(state: system.state, runner: system.runner, runtime: system.runtime, isRoot: false)
        byID(results) { id in
            XCTAssertEqual(id["system.conflict.services"]?.state, .warning)
            XCTAssertTrue(id["system.conflict.services"]?.actual.contains("dev.example.wireguard-helper") ?? false)
            XCTAssertTrue(id["system.conflict.services"]?.actual.contains("local.sshd.wireguard") ?? false)
            XCTAssertFalse(id["system.conflict.services"]?.actual.contains("rothwire.serverd") ?? true)
            XCTAssertEqual(id["system.conflict.wireguard"]?.state, .warning)
            XCTAssertTrue(id["system.conflict.wireguard"]?.actual.contains("utun5") ?? false)
        }
    }

    func testSSHDTOutputWithRepeatedAllowUsersLines() {
        let paths = makeTempPaths()
        let runner = FakeCommandRunner()
        runner.stubOutput("/usr/sbin/sshd", ["-T", "-f", paths.sshMainConfigURL.path],
                          "allowusers alice\nallowusers bob\npasswordauthentication no\n")
        let toolkit = SystemToolkit(runner: runner, paths: paths, tools: ToolPaths(directory: paths.toolsDirectory))
        let result = toolkit.sshdEffectiveConfig()
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.values["allowusers"], "alice bob")
        var values = result.values
        values["kbdinteractiveauthentication"] = "no"
        values["pubkeyauthentication"] = "yes"
        values["permitrootlogin"] = "no"
        XCTAssertTrue(SystemToolkit.sshdMismatches(values: values, users: ["alice", "bob"]).isEmpty)
    }

    func testUserAccessProblems() {
        let system = makeHealthySystem()
        system.runner.stubOutput("/usr/bin/id", ["-Gn", "bob"], "staff\n")
        system.runner.stubOutput("/usr/bin/dscl", [".", "-read", "/Groups/com.apple.access_screensharing", "GroupMembership"], "GroupMembership: alice\n")
        system.runner.stub("/usr/bin/dscl", [".", "-read", "/Users/alice", "NFSHomeDirectory"],
                           result: CommandResult(exitCode: 1, stderr: "no user"))
        let evaluator = CheckEvaluator(paths: system.paths)
        let results = evaluator.evaluate(state: system.state, runner: system.runner, runtime: system.runtime, isRoot: false)
        byID(results) { id in
            XCTAssertEqual(id["ssh.user.alice"]?.state, .error)
            XCTAssertTrue(id["ssh.user.alice"]?.actual.contains("existiert nicht") ?? false)
            XCTAssertEqual(id["vnc.users"]?.state, .error)
            XCTAssertTrue(id["vnc.users"]?.actual.contains("bob") ?? false)
            XCTAssertEqual(id["vnc.users"]?.canFix, true)
        }
    }

    private func byID(_ results: [CheckResult], _ body: ([String: CheckResult]) -> Void) {
        var map: [String: CheckResult] = [:]
        for result in results { map[result.id] = result }
        body(map)
    }
}
