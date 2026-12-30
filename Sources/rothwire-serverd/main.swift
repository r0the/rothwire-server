import Foundation
import RothwireCore

func printUsage() -> Never {
    let usage = """
    rothwire-serverd \(rothwireVersion) – Hintergrunddienst für Rothwire Server

    Aufruf:
      rothwire-serverd --state <state.json> [--tools <verzeichnis>] [--status <status.json>] [--interval <sekunden>]

    Läuft als root über launchd. Liest den Zustand aus der angegebenen Datei,
    setzt SSH, Bildschirmfreigabe und den WireGuard-Tunnel um und schreibt
    regelmäßig einen Status nach /Library/Application Support/Rothwire Server/status.json.
    """
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(64)
}

var statePath: String?
var toolsPath = "/Library/PrivilegedHelperTools/rothwire-server/tools"
var statusPath = "/Library/Application Support/Rothwire Server/status.json"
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
        FileHandle.standardError.write(Data("rothwire-serverd: unbekanntes Argument \(arg)\n".utf8))
        exit(64)
    }
}

guard let statePath, !statePath.isEmpty else {
    printUsage()
}

guard geteuid() == 0 else {
    FileHandle.standardError.write(Data("rothwire-serverd: muss als root laufen (launchd) – für Tests rothwire-server check --direct verwenden.\n".utf8))
    exit(1)
}

let stateURL = URL(fileURLWithPath: statePath)
let statusURL = URL(fileURLWithPath: statusPath)
let paths = RothwirePaths(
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
let signalQueue = DispatchQueue(label: "dev.r0the.rothwire.serverd.signals")
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT] {
    let source = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
    source.setEventHandler { engine.requestStop() }
    source.resume()
    signalSources.append(source)
}

FileHandle.standardError.write(Data("rothwire-serverd \(rothwireVersion) gestartet (state: \(stateURL.path), tools: \(toolsPath), interval: \(Int(interval))s)\n".utf8))
engine.run()
FileHandle.standardError.write(Data("rothwire-serverd beendet\n".utf8))
