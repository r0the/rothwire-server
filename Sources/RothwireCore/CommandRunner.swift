import Foundation
import Darwin
import RothwireProcess

public struct CommandResult: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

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

/// Runs a short-lived process with private input/output files, a process group,
/// a deadline and bounded output capture.
public struct ProcessCommandRunner: CommandRunning {
    public init() {}

    private static let maximumOutputBytes = 1_048_576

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
              fm.createFile(atPath: errURL.path, contents: nil, attributes: attributes) else {
            try? fm.removeItem(at: outURL)
            try? fm.removeItem(at: errURL)
            return CommandResult(exitCode: 126, stderr: "could not create output files for \(executable)")
        }

        var inputURL: URL?
        defer {
            try? fm.removeItem(at: outURL)
            try? fm.removeItem(at: errURL)
            if let inputURL { try? fm.removeItem(at: inputURL) }
        }
        if let input {
            let url = tmpDir.appendingPathComponent("ra-cmd-\(id).in")
            guard fm.createFile(atPath: url.path, contents: input, attributes: attributes) else {
                return CommandResult(exitCode: 126, stderr: "could not create input file")
            }
            inputURL = url
        }

        var allocated: [UnsafeMutablePointer<Int8>] = []
        var argv: [UnsafeMutablePointer<Int8>?] = []
        var inputPtr: UnsafeMutablePointer<Int8>?
        var outPtr: UnsafeMutablePointer<Int8>?
        var errPtr: UnsafeMutablePointer<Int8>?
        defer {
            free(inputPtr)
            free(outPtr)
            free(errPtr)
            for pointer in allocated { free(pointer) }
        }
        for value in [executable] + arguments {
            guard let pointer = strdup(value) else {
                return CommandResult(exitCode: 126, stderr: "could not allocate argument")
            }
            allocated.append(pointer)
            argv.append(pointer)
        }
        argv.append(nil)
        inputPtr = inputURL.flatMap { strdup($0.path) }
        outPtr = strdup(outURL.path)
        errPtr = strdup(errURL.path)
        guard outPtr != nil, errPtr != nil, inputURL == nil || inputPtr != nil else {
            return CommandResult(exitCode: 126, stderr: "could not allocate process paths")
        }

        var pid: pid_t = 0
        let spawnResult = argv.withUnsafeMutableBufferPointer { buffer in
            rw_spawn(allocated[0], buffer.baseAddress, inputPtr, outPtr, errPtr, &pid)
        }
        guard spawnResult == 0, pid > 0 else {
            return CommandResult(exitCode: 126, stderr: "launch failed for \(executable)")
        }

        let outcome = Self.waitForProcess(pid, timeout: timeout)
        let stdout = Self.readLimited(outURL)
        let stderr = Self.readLimited(errURL)
        if outcome.timedOut {
            return CommandResult(
                exitCode: 124,
                stdout: stdout,
                stderr: "timeout after \(Int(timeout))s\n" + stderr
            )
        }
        return CommandResult(
            exitCode: Self.exitCode(for: outcome.status),
            stdout: stdout,
            stderr: stderr
        )
    }

    private static func waitForProcess(_ pid: pid_t, timeout: TimeInterval) -> (timedOut: Bool, status: Int32) {
        let deadline = Date().addingTimeInterval(max(0.1, timeout))
        var status: Int32 = 1
        while true {
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid || result < 0 {
                return (false, status)
            }
            if Date() >= deadline {
                // The spawn shim made the child a process-group leader.
                kill(-pid, SIGTERM)
                let grace = Date().addingTimeInterval(1.0)
                while Date() < grace {
                    let graceResult = waitpid(pid, &status, WNOHANG)
                    if graceResult == pid || graceResult < 0 {
                        return (true, status)
                    }
                    usleep(15_000)
                }
                kill(-pid, SIGKILL)
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                return (true, status)
            }
            usleep(15_000)
        }
    }

    private static func exitCode(for status: Int32) -> Int32 {
        // Darwin's wait-status macros are not exported to Swift.
        let statusBits = status & 127
        if statusBits == 0 { return (status >> 8) & 0xff }
        if statusBits != 0x7f { return 128 + statusBits }
        return 1
    }

    private static func readLimited(_ url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: maximumOutputBytes)
        return String(decoding: data, as: UTF8.self)
    }
}
