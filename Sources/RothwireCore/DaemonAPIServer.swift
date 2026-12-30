import Foundation
import Darwin

public final class DaemonAPIServer {
    public static let defaultSocketURL = URL(
        fileURLWithPath: "/var/run/rothwire-serverd/api.sock",
        isDirectory: false
    )

    private let engine: DaemonEngine
    private let runner: CommandRunning
    private let adminGroup: String
    public let socketURL: URL
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var stopped = false
    private let queue = DispatchQueue(label: "dev.r0the.rothwire.serverd.api")
    private let connectionQueue = DispatchQueue(
        label: "dev.r0the.rothwire.serverd.api.connections",
        attributes: .concurrent
    )

    public init(
        engine: DaemonEngine,
        runner: CommandRunning = ProcessCommandRunner(),
        adminGroup: String = "admin",
        socketURL: URL = DaemonAPIServer.defaultSocketURL
    ) {
        self.engine = engine
        self.runner = runner
        self.adminGroup = adminGroup
        self.socketURL = socketURL
    }

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard listener < 0 else { return }
        stopped = false
        let parent = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755]
        )
        if FileManager.default.fileExists(atPath: socketURL.path) {
            try FileManager.default.removeItem(at: socketURL)
        }
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM), 0)
        guard fd >= 0 else {
            throw DaemonAPIError.ioError("Socket konnte nicht erstellt werden")
        }
        DaemonAPISocket.disableSIGPIPE(on: fd)
        do {
            try DaemonAPISocket.bindSocket(fd, to: socketURL)
            guard listen(fd, 16) == 0 else {
                throw DaemonAPIError.ioError("Socket konnte nicht lauschen")
            }
            guard chmod(socketURL.path, 0o666) == 0 else {
                throw DaemonAPIError.ioError("Socket-Rechte konnten nicht gesetzt werden")
            }
            listener = fd
        } catch {
            close(fd)
            throw error
        }
        queue.async { [weak self] in self?.acceptLoop() }
    }

    public func stop() {
        lock.lock()
        stopped = true
        let fd = listener
        listener = -1
        lock.unlock()
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        if FileManager.default.fileExists(atPath: socketURL.path) {
            try? FileManager.default.removeItem(at: socketURL)
        }
    }

    private func acceptLoop() {
        while true {
            lock.lock()
            let fd = listener
            let shouldStop = stopped
            lock.unlock()
            guard !shouldStop, fd >= 0 else { break }
            let connection = accept(fd, nil, nil)
            if connection < 0 {
                if errno == EBADF || errno == EINVAL { break }
                continue
            }
            DaemonAPISocket.disableSIGPIPE(on: connection)
            connectionQueue.async { [weak self] in
                self?.handle(connection)
            }
        }
    }

    private func handle(_ connection: Int32) {
        defer { close(connection) }
        let peerUID: uid_t
        do {
            peerUID = try DaemonAPISocket.peerUID(for: connection)
        } catch {
            sendUnauthorized(connection)
            return
        }
        guard isAuthorized(peerUID: peerUID) else {
            sendUnauthorized(connection)
            return
        }
        do {
            let request: DaemonAPIRequest = try DaemonAPISocket.readFrame(
                DaemonAPIRequest.self,
                from: connection
            )
            let response = engine.apiHandle(request)
            try DaemonAPISocket.writeFrame(response, to: connection)
        } catch {
            let response = DaemonAPIResponse(
                ok: false,
                errorCode: "ioError",
                error: "API-Anfrage konnte nicht verarbeitet werden"
            )
            try? DaemonAPISocket.writeFrame(response, to: connection)
        }
    }

    func isAuthorized(peerUID: uid_t) -> Bool {
        if peerUID == 0 { return true }
        guard let entry = getpwuid(peerUID), let namePointer = entry.pointee.pw_name else {
            return false
        }
        return isAuthorized(username: String(cString: namePointer))
    }

    func isAuthorized(username: String) -> Bool {
        guard !username.isEmpty else { return false }
        let result = runner.run("/usr/bin/id", ["-Gn", username], timeout: 3)
        guard result.ok else { return false }
        let groups = result.stdout
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        return groups.contains(adminGroup)
    }

    private func sendUnauthorized(_ connection: Int32) {
        let response = DaemonAPIResponse(
            ok: false,
            errorCode: "unauthorized",
            error: "Administratorrechte in der \(adminGroup)-Gruppe erforderlich"
        )
        try? DaemonAPISocket.writeFrame(response, to: connection)
    }
}
