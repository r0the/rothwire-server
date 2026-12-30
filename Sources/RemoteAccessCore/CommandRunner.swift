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
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        let inPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = inPipe

        do {
            try process.run()
        } catch {
            return CommandResult(exitCode: 126, stderr: "launch failed: \(error.localizedDescription)")
        }

        // Write stdin and close it so the child sees EOF.
        if let input {
            inPipe.fileHandleForWriting.write(input)
        }
        try? inPipe.fileHandleForWriting.close()

        let group = DispatchGroup()
        let collect = Collect()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            collect.setStdout(data)
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            collect.setStderr(data)
            group.leave()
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
        group.wait()

        let stdout = String(decoding: collect.stdout, as: UTF8.self)
        let stderr = String(decoding: collect.stderr, as: UTF8.self)
        if timedOut {
            return CommandResult(exitCode: 124, stdout: stdout, stderr: "timeout after \(Int(timeout))s\n" + stderr)
        }
        return CommandResult(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr)
    }
}

private final class Collect: @unchecked Sendable {
    private let lock = NSLock()
    private var stdoutData = Data()
    private var stderrData = Data()

    func setStdout(_ data: Data) {
        lock.lock()
        stdoutData = data
        lock.unlock()
    }

    func setStderr(_ data: Data) {
        lock.lock()
        stderrData = data
        lock.unlock()
    }

    var stdout: Data {
        lock.lock()
        defer { lock.unlock() }
        return stdoutData
    }

    var stderr: Data {
        lock.lock()
        defer { lock.unlock() }
        return stderrData
    }
}
