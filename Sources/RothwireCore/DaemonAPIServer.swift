import Foundation
import Darwin

public final class DaemonAPIServer {
    public static let defaultSocketURL = URL(
        fileURLWithPath: "/var/run/rothwire-serverd/api.sock",
        isDirectory: false
    )

    private let engine: DaemonEngine
    private let ownerUID: uid_t
    public let socketURL: URL
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var stopped = false
    private let queue = DispatchQueue(label: "dev.r0the.rothwire.serverd.api")

    public init(
        engine: DaemonEngine,
        ownerUID: uid_t,
        socketURL: URL = DaemonAPIServer.defaultSocketURL
    ) {
        self.engine = engine
        self.ownerUID = ownerUID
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
            handle(connection)
        }
    }

    private func handle(_ connection: Int32) {
        defer { close(connection) }
        guard (try? DaemonAPISocket.peerUID(for: connection)) == ownerUID else {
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
}
