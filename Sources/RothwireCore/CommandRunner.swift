import Foundation

public struct CommandResult: Equatable, Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var ok: Bool { exitCode == 0 }

    public var combinedOutput: String {
        let out = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let err = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.isEmpty { return err }
        if err.isEmpty { return out }
        return out + "\n" + err
    }
}

public protocol CommandRunning: Sendable {
    func run(
        _ executable: String,
        _ arguments: [String],
        input: Data?,
        timeout: TimeInterval
    ) -> CommandResult
}

public extension CommandRunning {
    @discardableResult
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 5) -> CommandResult {
        run(executable, arguments, input: nil, timeout: timeout)
    }
}

/// Runs a short-lived process, captures stdout/stderr and enforces a timeout.
///
/// Output is redirected to private temporary files instead of pipes. Pipes
/// bridge between Foundation's `Process` and concurrent readers proved
/// unreliable in release builds (empty stdout for fast commands); regular
/// files keep the result deterministic and also avoid pipe buffer deadlocks.
public struct ProcessCommandRunner: CommandRunning {
    public init() {}

    public func run(
        _ executable: String,
        _ arguments: [String],
        input: Data?,
        timeout: TimeInterval
    ) -> CommandResult {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            return CommandResult(exitCode: 127, stderr: "not found: \(executable)")
        }
        let fm = FileManager.default
        let id = UUID().uuidString
        let tmpDir = fm.temporaryDirectory
        let outURL = tmpDir.appendingPathComponent("ra-cmd-\(id).out")
        let errURL = tmpDir.appendingPathComponent("ra-cmd-\(id).err")
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        guard fm.createFile(atPath: outURL.path, contents: nil, attributes: attributes),
              fm.createFile(atPath: errURL.path, contents: nil, attributes: attributes),
              let outHandle = try? FileHandle(forWritingTo: outURL),
              let errHandle = try? FileHandle(forWritingTo: errURL) else {
            try? fm.removeItem(at: outURL)
            try? fm.removeItem(at: errURL)
            return CommandResult(exitCode: 126, stderr: "could not create output files for \(executable)")
        }
        defer {
            try? fm.removeItem(at: outURL)
            try? fm.removeItem(at: errURL)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = outHandle
        process.standardError = errHandle

        var inputPipe: Pipe?
        if input != nil {
            let pipe = Pipe()
            process.standardInput = pipe
            inputPipe = pipe
        } else {
            process.standardInput = FileHandle.nullDevice
        }

        do {
            try process.run()
        } catch {
            try? outHandle.close()
            try? errHandle.close()
            return CommandResult(exitCode: 126, stderr: "launch failed: \(error.localizedDescription)")
        }

        if let input, let inputPipe {
            inputPipe.fileHandleForWriting.write(input)
            try? inputPipe.fileHandleForWriting.close()
        }

        let deadline = Date().addingTimeInterval(max(0.1, timeout))
        var timedOut = false
        while process.isRunning && Date() < deadline {
            usleep(15_000)
        }
        if process.isRunning {
            timedOut = true
            process.terminate()
            let grace = Date().addingTimeInterval(1.0)
            while process.isRunning && Date() < grace {
                usleep(15_000)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        process.waitUntilExit()
        try? outHandle.close()
        try? errHandle.close()

        let stdoutData = (try? Data(contentsOf: outURL)) ?? Data()
        let stderrData = (try? Data(contentsOf: errURL)) ?? Data()
        let stdout = String(decoding: stdoutData, as: UTF8.self)
        let stderr = String(decoding: stderrData, as: UTF8.self)

        if timedOut {
            return CommandResult(exitCode: 124, stdout: stdout, stderr: "timeout after \(Int(timeout))s\n" + stderr)
        }
        return CommandResult(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr)
    }
}
