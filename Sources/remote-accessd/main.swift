import Foundation
import RemoteAccessCore

func printUsage() -> Never {
    let usage = """
    remote-accessd \(remoteAccessVersion) – Hintergrunddienst für Remote Access

    Aufruf:
      remote-accessd --state <state.json> [--tools <verzeichnis>] [--status <status.json>] [--interval <sekunden>]

    Läuft als root über launchd. Liest den Zustand aus der angegebenen Datei,
    setzt SSH, Bildschirmfreigabe und den WireGuard-Tunnel um und schreibt
    regelmäßig einen Status nach /Library/Application Support/RemoteAccess/status.json.
    """
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(64)
}

var statePath: String?
var toolsPath = "/Library/PrivilegedHelperTools/remote-access/tools"
var statusPath = "/Library/Application Support/RemoteAccess/status.json"
var interval: TimeInterval = 5

var iterator = CommandLine.arguments.dropFirst().makeIterator()
while let arg = iterator.next() {
    switch arg {
    case "--state":
        statePath = iterator.next()
    case "--tools":
        toolsPath = iterator.next() ?? toolsPath
    case "--status":
        statusPath = iterator.next() ?? statusPath
    case "--interval":
        if let value = iterator.next(), let parsed = TimeInterval(value) { interval = parsed }
    case "--help", "-h":
        printUsage()
    default:
        FileHandle.standardError.write(Data("remote-accessd: unbekanntes Argument \(arg)\n".utf8))
        exit(64)
    }
}

guard let statePath, !statePath.isEmpty else {
    printUsage()
}

guard geteuid() == 0 else {
    FileHandle.standardError.write(Data("remote-accessd: muss als root laufen (launchd) – für Tests remote-access check --direct verwenden.\n".utf8))
    exit(1)
}

let stateURL = URL(fileURLWithPath: statePath)
let statusURL = URL(fileURLWithPath: statusPath)
let paths = RemoteAccessPaths(
    stateDirectory: stateURL.deletingLastPathComponent(),
    statusDirectory: statusURL.deletingLastPathComponent(),
    toolsDirectory: URL(fileURLWithPath: toolsPath)
)

// Make sure a status directory exists even before the first state arrives.
try? FileManager.default.createDirectory(at: paths.statusDirectory, withIntermediateDirectories: true)

let engine = DaemonEngine(
    paths: paths,
    tools: ToolPaths(directory: paths.toolsDirectory),
    runner: ProcessCommandRunner(),
    checkInterval: interval
)

signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
let signalQueue = DispatchQueue(label: "dev.wintermute.remote-accessd.signals")
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT] {
    let source = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
    source.setEventHandler { engine.requestStop() }
    source.resume()
    signalSources.append(source)
}

FileHandle.standardError.write(Data("remote-accessd \(remoteAccessVersion) gestartet (state: \(stateURL.path), tools: \(toolsPath), interval: \(Int(interval))s)\n".utf8))
engine.run()
FileHandle.standardError.write(Data("remote-accessd beendet\n".utf8))
