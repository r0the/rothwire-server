import Darwin
import Foundation
import RothwireCore

signal(SIGPIPE, SIG_IGN)
let paths = RothwirePaths.default()
let apiClient = DaemonAPIClient()
let statusStore = StatusStore(paths: paths)
let english = AppLocalizer(language: .english)
var stateRevision: String?
var stateExists = false

func englishText(_ source: String) -> String {
    english.text(source)
}

func englishCheck(_ check: CheckResult) -> CheckResult {
    english.check(check)
}

func englishSnapshot(_ snapshot: StatusSnapshot) -> StatusSnapshot {
    var copy = snapshot
    copy.stateError = snapshot.stateError.map(englishText)
    copy.checks = snapshot.checks.map(englishCheck)
    copy.recentEvents = snapshot.recentEvents.map { event in
        var localized = event
        localized.message = englishText(event.message)
        return localized
    }
    if var reconcile = snapshot.latestReconcile {
        reconcile.changes = reconcile.changes.map(englishText)
        reconcile.errors = reconcile.errors.map(englishText)
        copy.latestReconcile = reconcile
    }
    if var endpoint = snapshot.endpoint {
        endpoint.detail = endpoint.detail.map(englishText)
        copy.endpoint = endpoint
    }
    if var dyndns = snapshot.dyndns {
        dyndns.message = dyndns.message.map(englishText)
        copy.dyndns = dyndns
    }
    return copy
}

func writeErr(_ message: String) {
    FileHandle.standardError.write(Data((englishText(message) + "\n").utf8))
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    writeErr("rothwire-server: \(englishText(message))")
    exit(code)
}

func printHelp() {
    print("""
    rothwire-server \(rothwireVersion) – Control and diagnostics for Rothwire Server

    Usage:
      rothwire-server status [--json]            Show the last background service status
      rothwire-server check [--direct] [--json]  Show checks (--direct: check this Mac directly, without the service)
      rothwire-server init [--users a,b] [--enable] [--endpoint host] [--force]
                                                 Create the state file (normally done by the app)
      rothwire-server peer list                  List WireGuard clients
      rothwire-server peer add <name> [--no-psk]
                                                 Create a client and print its configuration
      rothwire-server peer conf <name>           Print the client configuration (standard .conf)
      rothwire-server peer remove <name>         Remove a client
      rothwire-server version                    Show the version

    State file: \(paths.stateFileURL.path)
    Status file: \(paths.statusFileURL.path)
    """)
}

func encodeJSON<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else {
        return "{}"
    }
    return text
}

let timestampFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
}()

func stateLabel(_ state: CheckState) -> String {
    switch state {
    case .ok: return "OK    "
    case .info: return "INFO  "
    case .warning: return "WARN  "
    case .error: return "ERROR "
    case .disabled: return "OFF   "
    }
}

func printChecks(_ checks: [CheckResult], snapshot: StatusSnapshot?) {
    var lastCategory = ""
    for check in checks where check.state != .disabled {
        let localized = englishCheck(check)
        if localized.category != lastCategory {
            print("\n[\(localized.category)]")
            lastCategory = localized.category
        }
        print("  \(stateLabel(localized.state))  \(localized.title): \(localized.actual)")
        if localized.state != .ok, let hint = localized.hint, !hint.isEmpty {
            print("            → \(hint)")
        }
    }
    if let snapshot {
        let localized = englishSnapshot(snapshot)
        print("\nSummary: \(localized.errorCount) errors, \(localized.warningCount) warnings")
        if let reconcile = localized.latestReconcile, !reconcile.changes.isEmpty || !reconcile.errors.isEmpty {
            print("Last reconciliation: \(timestampFormatter.string(from: reconcile.at))")
            for change in reconcile.changes { print("  + \(change)") }
            for error in reconcile.errors { print("  ! \(error)") }
        }
        if !localized.recentEvents.isEmpty {
            print("\nRecent events:")
            for event in localized.recentEvents.prefix(8) {
                print("  \(timestampFormatter.string(from: event.at))  \(event.isError ? "!" : "·") \(event.message)")
            }
        }
    }
}

func loadStateOrFail() -> DesiredState {
    do {
        let result = try apiClient.getState()
        stateRevision = result.revision
        stateExists = result.exists
        if let error = result.error {
            fail(error)
        }
        guard let state = result.state else {
            fail("No valid state found (\(paths.stateFileURL.path)). Run ‘rothwire-server init’ or use the app first.")
        }
        return state
    } catch {
        fail("State could not be read: \(englishText(error.localizedDescription))")
    }
}

func saveState(_ state: DesiredState) {
    do {
        let updated = try apiClient.setState(
            state,
            expectedRevision: stateRevision,
            createOnly: !stateExists
        )
        stateRevision = updated.revision
        stateExists = updated.exists
    } catch {
        fail("State could not be saved: \(englishText(error.localizedDescription))")
    }
}

// MARK: - Argument parsing

var arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else {
    printHelp()
    exit(0)
}
arguments.removeFirst()

func flag(_ name: String) -> Bool {
    if let index = arguments.firstIndex(of: name) {
        arguments.remove(at: index)
        return true
    }
    return false
}

func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name) else { return nil }
    guard index + 1 < arguments.count else { fail("Missing value for \(name)") }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...(index + 1))
    return value
}

switch command {
case "version", "--version", "-v":
    print(rothwireVersion)

case "help", "--help", "-h":
    printHelp()

case "status":
    let asJSON = flag("--json")
    guard let snapshot = statusStore.load() else {
        fail("No status available (\(paths.statusFileURL.path)). Is the background service (rothwire-serverd) running?")
    }
    if asJSON {
        print(encodeJSON(englishSnapshot(snapshot)))
    } else {
        let age = Int(Date().timeIntervalSince(snapshot.generatedAt))
        print("Rothwire Server \(snapshot.daemon.version) – status from \(timestampFormatter.string(from: snapshot.generatedAt)) (age \(max(0, age)) s)")
        print("Daemon: PID \(snapshot.daemon.pid), interval \(Int(snapshot.daemon.checkInterval)) s")
        if let error = snapshot.stateError {
            print("State error: \(englishText(error))")
        }
        if !snapshot.stateLoaded {
            print("\nNot initialized yet: no state file at \(paths.stateFileURL.path).")
        }
        printChecks(snapshot.checks, snapshot: snapshot)
    }

case "check":
    let asJSON = flag("--json")
    let direct = flag("--direct")
    if direct {
        let state = loadStateOrFail()
        let runner = ProcessCommandRunner()
        let evaluator = CheckEvaluator(paths: paths)
        let checks = evaluator.evaluate(
            state: state,
            runner: runner,
            runtime: nil,
            wireguardLastError: nil,
            isRoot: geteuid() == 0
        )
        if asJSON {
            print(encodeJSON(checks.map(englishCheck)))
        } else {
            let privilege = geteuid() == 0 ? "root" : "unprivileged"
            print("Direct check (without background service, \(privilege))")
            printChecks(checks, snapshot: nil)
        }
    } else {
        guard let snapshot = statusStore.load() else {
            fail("No status available. Start the background service or use ‘rothwire-server check --direct’.")
        }
        if asJSON {
            print(encodeJSON(englishSnapshot(snapshot)))
        } else {
            printChecks(snapshot.checks, snapshot: snapshot)
        }
    }

case "init":
    let force = flag("--force")
    let enable = flag("--enable")
    let usersOption = option("--users")
    let endpoint = option("--endpoint") ?? ""
    let current: DaemonAPIState
    do {
        current = try apiClient.getState()
    } catch {
        fail("State could not be read: \(englishText(error.localizedDescription))")
    }
    stateRevision = current.revision
    stateExists = current.exists
    if current.exists && !force {
        fail("State already exists (\(paths.stateFileURL.path)). Use --force to overwrite it.")
    }
    let currentUser = NSUserName()
    let users: [String]?
    if let usersOption {
        let parsed = usersOption.split(separator: ",").map { String($0) }
        let sanitized = DesiredState.sanitizedUsers(parsed)
        guard !sanitized.isEmpty else { fail("No valid usernames in --users") }
        users = sanitized
    } else {
        users = [currentUser]
    }
    let state = DesiredState.initial(currentUser: currentUser, users: users, enableAll: enable, endpoint: endpoint)
    saveState(state)
    print("State created: \(paths.stateFileURL.path)")
    print("Users: \(state.users.joined(separator: ", "))")
    print("Features: SSH \(state.features.ssh ? "on" : "off"), VNC \(state.features.vnc ? "on" : "off"), WireGuard \(state.features.wireguard ? "on" : "off")")
    print("The background service applies changes automatically when it is running.")

case "peer":
    guard let sub = arguments.first else { fail("Missing peer subcommand: peer list|add|conf|remove") }
    let resolvedEndpoint: (DesiredState) -> ResolvedEndpoint = { state in
        WireGuardConfig.resolveEndpoint(
            settings: state.wireguard,
            info: statusStore.load()?.endpoint,
            dynDNS: state.dynDNS
        )
    }
    arguments.removeFirst()
    switch sub {
    case "list":
        let state = loadStateOrFail()
        if state.peers.isEmpty {
            print("No clients configured.")
        } else {
            for peer in state.peers {
                print("\(peer.name)\t\(peer.address)\t\(peer.publicKey)")
            }
        }
    case "add":
        let noPSK = flag("--no-psk")
        guard let name = arguments.first else { fail("Missing client name") }
        var state = loadStateOrFail()
        do {
            let peer = try state.addPeer(name: name, presharedKey: !noPSK)
            saveState(state)
            writeErr("Client ‘\(peer.name)’ created: \(peer.address)/32")
            let resolved = resolvedEndpoint(state)
            if state.wireguard.endpoint.isEmpty {
                switch resolved.source {
                case .dyndns:
                    writeErr("Endpoint: \(resolved.host):\(resolved.port) (DynDNS hostname)")
                case .publicIP:
                    writeErr("Endpoint: \(resolved.host):\(resolved.port) (public IP, reachable from outside)")
                case .localIP:
                    writeErr("Endpoint: \(resolved.host):\(resolved.port) (local IP – public IP not reachable; forward UDP \(resolved.port) in the router)")
                case .wireguardIP:
                    writeErr("Hint: endpoint not yet determined (background service status missing) – client profiles use the WireGuard IP \(resolved.host).")
                case .manual:
                    break
                }
            }
            print(WireGuardConfig.renderClientConf(state, peer: peer, endpoint: resolved), terminator: "")
        } catch {
            fail("Client could not be created: \(englishText(error.localizedDescription))")
        }
    case "conf":
        guard let name = arguments.first else { fail("Missing client name for peer conf") }
        let state = loadStateOrFail()
        guard let peer = state.peer(named: name) else { fail("Client ‘\(name)’ not found.") }
        let resolved = resolvedEndpoint(state)
        print(WireGuardConfig.renderClientConf(state, peer: peer, endpoint: resolved), terminator: "")
    case "remove":
        guard let name = arguments.first else { fail("Missing client name for peer remove") }
        var state = loadStateOrFail()
        guard let peer = state.peer(named: name) else { fail("Client ‘\(name)’ not found.") }
        state.removePeer(id: peer.id)
        saveState(state)
        print("Client ‘\(peer.name)’ removed.")
    default:
        fail("Unknown peer subcommand: \(sub)")
    }

default:
    fail("Unknown command ‘\(command)’. Use ‘rothwire-server help’ to list all commands.")
}
