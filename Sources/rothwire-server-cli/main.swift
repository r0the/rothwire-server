import Darwin
import Foundation
import RothwireCore

signal(SIGPIPE, SIG_IGN)
let paths = RothwirePaths.default()
let apiClient = DaemonAPIClient()
let statusStore = StatusStore(paths: paths)
var stateRevision: String?
var stateExists = false

func writeErr(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    writeErr("rothwire-server: \(message)")
    exit(code)
}

func printHelp() {
    print("""
    rothwire-server \(rothwireVersion) – Steuerung und Diagnose für Rothwire Server

    Aufrufe:
      rothwire-server status [--json]            Letzten Status des Hintergrunddienstes anzeigen
      rothwire-server check [--direct] [--json]  Checks anzeigen (--direct: direkt auf diesem Mac, ohne Dienst)
      rothwire-server init [--users a,b] [--enable] [--endpoint host] [--force]
                                               Zustandsdatei anlegen (normalerweise macht das die App)
      rothwire-server peer list                  WireGuard-Clients auflisten
      rothwire-server peer add <name> [--no-psk]
                                               Client anlegen und Client-Konfiguration ausgeben
      rothwire-server peer conf <name>           Client-Konfiguration ausgeben (Standard-.conf)
      rothwire-server peer remove <name>         Client entfernen
      rothwire-server version                    Version anzeigen

    Zustandsdatei: \(paths.stateFileURL.path)
    Statusdatei:   \(paths.statusFileURL.path)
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
    case .error: return "FEHLER"
    case .disabled: return "AUS   "
    }
}

func printChecks(_ checks: [CheckResult], snapshot: StatusSnapshot?) {
    var lastCategory = ""
    for check in checks where check.state != .disabled {
        if check.category != lastCategory {
            print("\n[\(check.category)]")
            lastCategory = check.category
        }
        print("  \(stateLabel(check.state))  \(check.title): \(check.actual)")
        if check.state != .ok, let hint = check.hint, !hint.isEmpty {
            print("            → \(hint)")
        }
    }
    if let snapshot {
        print("\nZusammenfassung: \(snapshot.errorCount) Fehler, \(snapshot.warningCount) Warnungen")
        if let reconcile = snapshot.latestReconcile, !reconcile.changes.isEmpty || !reconcile.errors.isEmpty {
            print("Letzte Anpassung: \(timestampFormatter.string(from: reconcile.at))")
            for change in reconcile.changes { print("  + \(change)") }
            for error in reconcile.errors { print("  ! \(error)") }
        }
        if !snapshot.recentEvents.isEmpty {
            print("\nLetzte Ereignisse:")
            for event in snapshot.recentEvents.prefix(8) {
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
            fail("Kein gültiger Zustand gefunden (\(paths.stateFileURL.path)). Zuerst „rothwire-server init“ oder die App verwenden.")
        }
        return state
    } catch {
        fail("Zustand nicht lesbar: \(error.localizedDescription)")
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
        fail("Zustand konnte nicht gespeichert werden: \(error.localizedDescription)")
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
    guard index + 1 < arguments.count else { fail("Wert für \(name) fehlt") }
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
        fail("Kein Status verfügbar (\(paths.statusFileURL.path)). Läuft der Hintergrunddienst (rothwire-serverd)?")
    }
    if asJSON {
        print(encodeJSON(snapshot))
    } else {
        let age = Int(Date().timeIntervalSince(snapshot.generatedAt))
        print("Rothwire Server \(snapshot.daemon.version) – Status von \(timestampFormatter.string(from: snapshot.generatedAt)) (vor \(max(0, age)) s)")
        print("Daemon: PID \(snapshot.daemon.pid), Intervall \(Int(snapshot.daemon.checkInterval)) s")
        if let error = snapshot.stateError {
            print("Zustandsfehler: \(error)")
        }
        if !snapshot.stateLoaded {
            print("\nNoch nicht eingerichtet: keine Zustandsdatei unter \(paths.stateFileURL.path).")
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
            print(encodeJSON(checks))
        } else {
            print("Direkte Prüfung (ohne Hintergrunddienst, \(geteuid() == 0 ? "als root" : "ohne root"))")
            printChecks(checks, snapshot: nil)
        }
    } else {
        guard let snapshot = statusStore.load() else {
            fail("Kein Status verfügbar. Entweder den Hintergrunddienst starten oder „rothwire-server check --direct“ verwenden.")
        }
        if asJSON {
            print(encodeJSON(snapshot))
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
        fail("Zustand konnte nicht gelesen werden: \(error.localizedDescription)")
    }
    stateRevision = current.revision
    stateExists = current.exists
    if current.exists && !force {
        fail("Zustand existiert bereits (\(paths.stateFileURL.path)). Mit --force überschreiben.")
    }
    let currentUser = NSUserName()
    let users: [String]?
    if let usersOption {
        let parsed = usersOption.split(separator: ",").map { String($0) }
        let sanitized = DesiredState.sanitizedUsers(parsed)
        guard !sanitized.isEmpty else { fail("Keine gültigen Benutzernamen in --users") }
        users = sanitized
    } else {
        users = [currentUser]
    }
    let state = DesiredState.initial(currentUser: currentUser, users: users, enableAll: enable, endpoint: endpoint)
    saveState(state)
    print("Zustand angelegt: \(paths.stateFileURL.path)")
    print("Benutzer: \(state.users.joined(separator: ", "))")
    print("Features: SSH \(state.features.ssh ? "an" : "aus"), VNC \(state.features.vnc ? "an" : "aus"), WireGuard \(state.features.wireguard ? "an" : "aus")")
    print("Der Hintergrunddienst übernimmt die Änderungen automatisch, sobald er läuft.")

case "peer":
    guard let sub = arguments.first else { fail("Unterbefehl fehlt: peer list|add|conf|remove") }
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
            print("Keine Clients angelegt.")
        } else {
            for peer in state.peers {
                print("\(peer.name)\t\(peer.address)\t\(peer.publicKey)")
            }
        }
    case "add":
        let noPSK = flag("--no-psk")
        guard let name = arguments.first else { fail("Name fehlt: peer add <name>") }
        var state = loadStateOrFail()
        do {
            let peer = try state.addPeer(name: name, presharedKey: !noPSK)
            saveState(state)
            writeErr("Client „\(peer.name)“ angelegt: \(peer.address)/32")
            let resolved = resolvedEndpoint(state)
            if state.wireguard.endpoint.isEmpty {
                switch resolved.source {
                case .dyndns:
                    writeErr("Endpoint: \(resolved.host):\(resolved.port) (DynDNS-Hostname)")
                case .publicIP:
                    writeErr("Endpoint: \(resolved.host):\(resolved.port) (öffentliche IP, von aussen erreichbar)")
                case .localIP:
                    writeErr("Endpoint: \(resolved.host):\(resolved.port) (lokale IP – öffentliche IP nicht erreichbar; UDP \(resolved.port) im Router freigeben)")
                case .wireguardIP:
                    writeErr("Hinweis: Endpoint noch nicht ermittelt (Status des Hintergrunddienstes fehlt) – Client-Profile verwenden die WireGuard-IP \(resolved.host).")
                case .manual:
                    break
                }
            }
            print(WireGuardConfig.renderClientConf(state, peer: peer, endpoint: resolved), terminator: "")
        } catch {
            fail("Client konnte nicht angelegt werden: \(error.localizedDescription)")
        }
    case "conf":
        guard let name = arguments.first else { fail("Name fehlt: peer conf <name>") }
        let state = loadStateOrFail()
        guard let peer = state.peer(named: name) else { fail("Client „\(name)“ nicht gefunden.") }
        let resolved = resolvedEndpoint(state)
        print(WireGuardConfig.renderClientConf(state, peer: peer, endpoint: resolved), terminator: "")
    case "remove":
        guard let name = arguments.first else { fail("Name fehlt: peer remove <name>") }
        var state = loadStateOrFail()
        guard let peer = state.peer(named: name) else { fail("Client „\(name)“ nicht gefunden.") }
        state.removePeer(id: peer.id)
        saveState(state)
        print("Client „\(peer.name)“ entfernt.")
    default:
        fail("Unbekannter peer-Unterbefehl: \(sub)")
    }

default:
    fail("Unbekannter Befehl „\(command)“. „rothwire-server help“ zeigt alle Aufrufe.")
}
