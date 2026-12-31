import Foundation
import RothwireCore
import Darwin

let english = AppLocalizer(language: .english)

func printUsage() -> Never {
    let usage = """
    rothwire-serverd \(rothwireVersion) – Background service for Rothwire Server

    Usage:
      rothwire-serverd --owner <user> [--tools <directory>] [--status <status.json>] [--interval <seconds>]

    Runs as root via launchd. The state is stored in a root-owned system directory;
    the app and CLI use the local daemon API with peer UID authorization.
    """
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(64)
}

var ownerName: String?
var toolsPath = "/Library/PrivilegedHelperTools/rothwire-server/tools"
var statusPath = "/Library/Application Support/Rothwire Server/status.json"
var interval: TimeInterval = 5

var iterator = CommandLine.arguments.dropFirst().makeIterator()
while let arg = iterator.next() {
    switch arg {
    case "--owner":
        ownerName = iterator.next()
    case "--tools":
        toolsPath = iterator.next() ?? toolsPath
    case "--status":
        statusPath = iterator.next() ?? statusPath
    case "--interval":
        if let value = iterator.next(), let parsed = TimeInterval(value) { interval = parsed }
    case "--help", "-h":
        printUsage()
    default:
        FileHandle.standardError.write(Data("rothwire-serverd: unknown argument \(arg)\n".utf8))
        exit(64)
    }
}

guard let ownerName, !ownerName.isEmpty else {
    printUsage()
}

guard geteuid() == 0 else {
    FileHandle.standardError.write(Data("rothwire-serverd: must run as root (launchd).\n".utf8))
    exit(1)
}

guard let ownerEntry = getpwnam(ownerName) else {
    FileHandle.standardError.write(Data("rothwire-serverd: owner user not found\n".utf8))
    exit(1)
}
guard let homePointer = ownerEntry.pointee.pw_dir else {
    FileHandle.standardError.write(Data("rothwire-serverd: owner home directory not found\n".utf8))
    exit(1)
}
let ownerUID = ownerEntry.pointee.pw_uid
let ownerHome = String(cString: homePointer)
let statusURL = URL(fileURLWithPath: statusPath)
let paths = RothwirePaths(
    stateDirectory: RothwirePaths.systemStateDirectory,
    statusDirectory: statusURL.deletingLastPathComponent(),
    toolsDirectory: URL(fileURLWithPath: toolsPath),
    stateOwnerUID: ownerUID,
    userHomeDirectory: URL(fileURLWithPath: ownerHome, isDirectory: true)
)

// Make sure a status directory exists even before the first state arrives.
try? FileManager.default.createDirectory(at: paths.statusDirectory, withIntermediateDirectories: true)

let runner = ProcessCommandRunner()
let engine = DaemonEngine(
    paths: paths,
    tools: ToolPaths(directory: paths.toolsDirectory),
    runner: runner,
    checkInterval: interval
)
let apiServer = DaemonAPIServer(engine: engine, runner: runner)
do {
    try apiServer.start()
} catch {
    apiServer.stop()
    let message = english.text(error.localizedDescription)
    FileHandle.standardError.write(Data("rothwire-serverd: could not start API: \(message)\n".utf8))
    exit(1)
}

signal(SIGPIPE, SIG_IGN)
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

FileHandle.standardError.write(Data("rothwire-serverd \(rothwireVersion) started (state: \(paths.stateFileURL.path), owner: \(ownerName), tools: \(toolsPath), interval: \(Int(interval))s)\n".utf8))
engine.run()
apiServer.stop()
FileHandle.standardError.write(Data("rothwire-serverd stopped\n".utf8))
