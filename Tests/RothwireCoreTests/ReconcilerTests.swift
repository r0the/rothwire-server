import XCTest
@testable import RothwireCore

final class ReconcilerTests: XCTestCase {
    func testReconcileWritesDropInAndEnablesSSH() throws {
        let paths = makeTempPaths()
        writeFile(paths.sshMainConfigURL, "Include /etc/ssh/sshd_config.d/*\n")
        let state = makeTestState(features: FeatureFlags(ssh: true), users: ["alice", "bob"])
        let runner = FakeCommandRunner()
        runner.stub("/bin/launchctl", result: CommandResult(exitCode: 0))
        runner.stubOutput("/bin/launchctl", ["print-disabled", "system"], "\"com.openssh.sshd\" => disabled\n")
        runner.stubOutput("/usr/sbin/sshd", ["-T", "-f", paths.sshMainConfigURL.path],
                          "passwordauthentication no\nkbdinteractiveauthentication no\npubkeyauthentication yes\npermitrootlogin no\nallowusers alice bob\n")
        runner.stubOutput("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"], "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\nsshd 1 root 5u IPv4 0x1 0t0 TCP *:22 (LISTEN)\n")
        runner.stubOutput("/usr/bin/pmset", ["-g", "custom"], "AC Power:\n sleep 0\n womp 1\n autorestart 1\n")
        runner.stubOutput("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], "Firewall is enabled. (State = 1)\n")

        let reconciler = Reconciler(paths: paths)
        runner.stubOutput("/bin/launchctl", ["print-disabled", "system"], "\"com.openssh.sshd\" => disabled\n\"com.apple.screensharing\" => enabled\n")
        let outcome = reconciler.reconcile(state: state, runner: runner)
        XCTAssertEqual(outcome.errors, [])
        XCTAssertTrue(outcome.changes.contains("SSH-Drop-in geschrieben"), "\(outcome.changes)")
        XCTAssertTrue(outcome.changes.contains("Remote Login aktiviert"), "\(outcome.changes)")
        let content = try String(contentsOf: paths.sshDropInURL, encoding: .utf8)
        XCTAssertEqual(content, SystemToolkit.renderSSHDDropIn(users: ["alice", "bob"]))
        let attrs = try FileManager.default.attributesOfItem(atPath: paths.sshDropInURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o644)
        XCTAssertTrue(runner.didRun("/bin/launchctl", containing: "enable system/com.openssh.sshd"))

        // Second run on an already configured system: no changes at all.
        let runner2 = FakeCommandRunner()
        runner2.stubOutput("/bin/launchctl", ["print-disabled", "system"],
                           "\"com.apple.screensharing\" => disabled\n\"com.openssh.sshd\" => enabled\n")
        runner2.stubOutput("/usr/sbin/sshd", ["-T", "-f", paths.sshMainConfigURL.path],
                           "passwordauthentication no\nkbdinteractiveauthentication no\npubkeyauthentication yes\npermitrootlogin no\nallowusers alice bob\n")
        runner2.stubOutput("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"], "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\nsshd 1 root 5u IPv4 0x1 0t0 TCP *:22 (LISTEN)\n")
        runner2.stubOutput("/usr/bin/pmset", ["-g", "custom"], "AC Power:\n sleep 0\n womp 1\n autorestart 1\n")
        runner2.stubOutput("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], "Firewall is enabled. (State = 1)\n")
        let second = reconciler.reconcile(state: state, runner: runner2)
        XCTAssertTrue(second.isEmpty, "Unerwartete Änderungen: \(second.changes) / \(second.errors)")
    }

    func testReloadsSSHDOnConfigDrift() throws {
        let paths = makeTempPaths()
        writeFile(paths.sshMainConfigURL, "Include /etc/ssh/sshd_config.d/*\n")
        writeFile(paths.sshDropInURL, SystemToolkit.renderSSHDDropIn(users: ["alice"]))
        let state = makeTestState(features: FeatureFlags(ssh: true), users: ["alice"])
        let runner = FakeCommandRunner()
        runner.stubOutput("/bin/launchctl", ["print-disabled", "system"], "\"com.openssh.sshd\" => enabled\n")
        runner.stubOutput("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"], "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\nsshd 1 root 5u IPv4 0x1 0t0 TCP *:22 (LISTEN)\n")
        runner.stubOutput("/usr/sbin/sshd", ["-T", "-f", paths.sshMainConfigURL.path],
                          "passwordauthentication yes\nkbdinteractiveauthentication no\npubkeyauthentication yes\npermitrootlogin no\nallowusers alice\n")
        runner.stubOutput("/usr/bin/pmset", ["-g", "custom"], "AC Power:\n sleep 0\n womp 1\n autorestart 1\n")
        runner.stubOutput("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], "Firewall is enabled. (State = 1)\n")
        runner.stubOutput("/bin/ps", ["-axo", "pid=,command="],
                          "4242 sshd: /usr/sbin/sshd -D [listener] 0 of 10-100 startups\n")
        runner.stub("/bin/kill", result: CommandResult(exitCode: 0))

        let outcome = Reconciler(paths: paths).reconcile(state: state, runner: runner)
        XCTAssertEqual(outcome.errors, [])
        XCTAssertTrue(outcome.changes.contains("sshd neu geladen"), "\(outcome.changes)")
        XCTAssertTrue(runner.didRun("/bin/kill", containing: "-HUP 4242"))
    }

    func testDisableSSHAndVNCWhenFeaturesOff() {
        let paths = makeTempPaths()
        writeFile(paths.sshDropInURL, SystemToolkit.renderSSHDDropIn(users: ["alice"]))
        let state = makeTestState(features: FeatureFlags(), users: ["alice"])
        let runner = FakeCommandRunner()
        runner.stubOutput("/bin/launchctl", ["print-disabled", "system"],
                          "\"com.openssh.sshd\" => enabled\n\"com.apple.screensharing\" => enabled\n")
        runner.stub("/bin/launchctl", result: CommandResult(exitCode: 0))
        runner.stub("/usr/sbin/systemsetup", result: CommandResult(exitCode: 0))
        runner.stubOutput("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"], "")
        runner.stub("/usr/bin/pgrep", result: CommandResult(exitCode: 1))

        let outcome = Reconciler(paths: paths).reconcile(state: state, runner: runner)
        XCTAssertEqual(outcome.errors, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.sshDropInURL.path))
        XCTAssertTrue(outcome.changes.contains("SSH-Drop-in entfernt"), "\(outcome.changes)")
        XCTAssertTrue(outcome.changes.contains("Remote Login deaktiviert"), "\(outcome.changes)")
        XCTAssertTrue(outcome.changes.contains("Bildschirmfreigabe deaktiviert"), "\(outcome.changes)")
        XCTAssertTrue(runner.didRun("/bin/launchctl", containing: "disable system/com.openssh.sshd"))
        XCTAssertTrue(runner.didRun("/bin/launchctl", containing: "disable system/com.apple.screensharing"))
        // No energy or firewall actions when every feature is off.
        XCTAssertFalse(runner.didRun("/usr/bin/pmset", containing: "-a"))
    }

    func testPureServerModeOffDoesNotApplySleepSetting() {
        let paths = makeTempPaths()
        var state = makeTestState(features: FeatureFlags(ssh: true), users: ["alice"])
        state.pureServerMode = false
        writeFile(paths.sshMainConfigURL, "Include /etc/ssh/sshd_config.d/*\n")
        let runner = FakeCommandRunner()
        runner.stubOutput("/bin/launchctl", ["print-disabled", "system"],
                          "\"com.openssh.sshd\" => enabled\n\"com.apple.screensharing\" => disabled\n")
        runner.stubOutput("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"],
                          "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\nsshd 1 root 5u IPv4 0x1 0t0 TCP *:22 (LISTEN)\n")
        runner.stubOutput("/usr/sbin/sshd", ["-T", "-f", paths.sshMainConfigURL.path],
                          "passwordauthentication no\nkbdinteractiveauthentication no\npubkeyauthentication yes\npermitrootlogin no\nallowusers alice\n")
        runner.stub("/usr/bin/pmset", result: CommandResult(exitCode: 0))
        runner.stubOutput("/usr/bin/pmset", ["-g", "custom"], "AC Power:\n sleep 1\n womp 0\n autorestart 0\n")
        runner.stubOutput("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], "Firewall is enabled. (State = 1)\n")

        let outcome = Reconciler(paths: paths).reconcile(state: state, runner: runner)
        XCTAssertEqual(outcome.errors, [])
        XCTAssertTrue(outcome.changes.contains("Energieeinstellungen angepasst: autorestart 1 womp 1"), "\(outcome.changes)")
        XCTAssertFalse(runner.didRun("/usr/bin/pmset", containing: "sleep 0"))
    }

    func testVNCUserACLEnergyAndFirewall() {
        let paths = makeTempPaths()
        let state = makeTestState(features: FeatureFlags(vnc: true), users: ["alice", "bob"])
        let runner = FakeCommandRunner()
        runner.stub("/bin/launchctl", result: CommandResult(exitCode: 0))
        runner.stubOutput("/bin/launchctl", ["print-disabled", "system"],
                          "\"com.openssh.sshd\" => disabled\n\"com.apple.screensharing\" => enabled\n")
        runner.stub("/usr/bin/pgrep", ["-x", "screensharingd"], result: CommandResult(exitCode: 0))
        runner.stubOutput("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"], "COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\nlaunchd 1 root 6u IPv6 0x2 0t0 TCP *:5900 (LISTEN)\n")
        runner.stub("/usr/bin/dscl", [".", "-read", "/Groups/com.apple.access_screensharing", "RecordName"],
                    result: CommandResult(exitCode: 0, stdout: "RecordName: com.apple.access_screensharing\n"))
        runner.stubOutput("/usr/bin/dscl", [".", "-read", "/Groups/com.apple.access_screensharing", "GroupMembership"], "GroupMembership: bob charlie\n")
        runner.stubOutput("/usr/bin/id", ["-Gn", "alice"], "staff\n")
        runner.stubOutput("/usr/bin/id", ["-Gn", "bob"], "staff com.apple.access_screensharing\n")
        runner.stub("/usr/sbin/dseditgroup", result: CommandResult(exitCode: 0))
        runner.stub("/usr/bin/pmset", result: CommandResult(exitCode: 0))
        runner.stubOutput("/usr/bin/pmset", ["-g", "custom"], "AC Power:\n sleep 1\n womp 0\n autorestart 0\n")
        runner.stub("/usr/libexec/ApplicationFirewall/socketfilterfw", result: CommandResult(exitCode: 0))
        runner.stubOutput("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], "Firewall is disabled. (State = 0)\n")

        let outcome = Reconciler(paths: paths).reconcile(state: state, runner: runner)
        XCTAssertEqual(outcome.errors, [])
        XCTAssertTrue(outcome.changes.contains("Bildschirmfreigabe-Zugriff für alice ergänzt"), "\(outcome.changes)")
        XCTAssertTrue(outcome.changes.contains("Energieeinstellungen angepasst: sleep 0 autorestart 1 womp 1"), "\(outcome.changes)")
        XCTAssertTrue(outcome.changes.contains("Firewall eingeschaltet"), "\(outcome.changes)")
        XCTAssertTrue(runner.didRun("/usr/sbin/dseditgroup", containing: "-a alice -t user com.apple.access_screensharing"))
        XCTAssertTrue(runner.didRun("/usr/sbin/dseditgroup", containing: "-o delete -t user charlie com.apple.access_screensharing"))
        XCTAssertTrue(outcome.changes.contains("Bildschirmfreigabe-Zugriff für charlie entfernt"), "\(outcome.changes)")
        XCTAssertFalse(runner.didRun("/usr/sbin/dseditgroup", containing: "bob"))
        XCTAssertTrue(runner.didRun("/usr/bin/pmset", containing: "-a sleep 0 autorestart 1 womp 1"))
        XCTAssertTrue(runner.didRun("/usr/libexec/ApplicationFirewall/socketfilterfw", containing: "--setglobalstate on"))
    }

    func testSSHEnableFallsBackToSystemSetupAndReportsFailure() {
        let paths = makeTempPaths()
        writeFile(paths.sshMainConfigURL, "Include /etc/ssh/sshd_config.d/*\n")
        let state = makeTestState(features: FeatureFlags(ssh: true), users: ["alice"])
        let runner = FakeCommandRunner()
        runner.stubOutput("/bin/launchctl", ["print-disabled", "system"], "\"com.openssh.sshd\" => disabled\n")
        runner.stub("/bin/launchctl", result: CommandResult(exitCode: 0))
        runner.stubOutput("/usr/sbin/sshd", ["-T", "-f", paths.sshMainConfigURL.path],
                          "passwordauthentication no\nkbdinteractiveauthentication no\npubkeyauthentication yes\npermitrootlogin no\nallowusers alice\n")
        runner.stubOutput("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN"], "")
        runner.stub("/usr/sbin/systemsetup", result: CommandResult(exitCode: 1, stderr: "needs Full Disk Access"))
        runner.stubOutput("/usr/bin/pmset", ["-g", "custom"], "AC Power:\n sleep 0\n womp 1\n autorestart 1\n")
        runner.stubOutput("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], "Firewall is enabled. (State = 1)\n")

        let outcome = Reconciler(paths: paths).reconcile(state: state, runner: runner)
        XCTAssertTrue(runner.didRun("/usr/sbin/systemsetup", containing: "-setremotelogin on"))
        XCTAssertTrue(outcome.errors.contains { $0.contains("Full Disk Access") || $0.contains("Festplattenvollzugriff") }, "\(outcome.errors)")
        XCTAssertTrue(outcome.changes.contains("SSH-Drop-in geschrieben"))
    }
}
