import Foundation
import Darwin

enum DaemonAPISocket {
    static let maximumFrameSize = 1_048_576
    static let timeout = TimeInterval(2)

    /// Disable SIGPIPE for this socket so a disconnected peer results in an
    /// EPIPE error instead of terminating the daemon or app.
    static func disableSIGPIPE(on fd: Int32) {
        var enabled: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    }

    private struct PeerCredHeader {
        var version: UInt32
        var uid: uid_t
    }

    static func writeFrame<T: Encodable>(_ value: T, to fd: Int32) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let payload = try encoder.encode(value)
        guard payload.count <= maximumFrameSize else {
            throw DaemonAPIError.invalidRequest("Anfrage ist zu groß")
        }
        var length = UInt32(payload.count).bigEndian
        var frame = Data()
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(payload)
        try writeAll(frame, to: fd)
    }

    static func readFrame<T: Decodable>(_ type: T.Type, from fd: Int32) throws -> T {
        let header = try readExact(count: 4, from: fd)
        let length = UInt32(header[0]) << 24 | UInt32(header[1]) << 16
            | UInt32(header[2]) << 8 | UInt32(header[3])
        guard length > 0, length <= maximumFrameSize else {
            throw DaemonAPIError.invalidRequest("Ungültige Frame-Länge")
        }
        let payload = try readExact(count: Int(length), from: fd)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: payload)
    }

    static func peerUID(for fd: Int32) throws -> uid_t {
        // struct xucred is larger than its first two fields. A fixed buffer avoids
        // depending on the unstable Darwin xucred declaration in Swift.
        var storage = [UInt8](repeating: 0, count: 256)
        var length = socklen_t(storage.count)
        let result = storage.withUnsafeMutableBytes { raw in
            getsockopt(fd, SOL_LOCAL, LOCAL_PEERCRED, raw.baseAddress, &length)
        }
        guard result == 0, length >= socklen_t(MemoryLayout<PeerCredHeader>.size) else {
            throw DaemonAPIError.unauthorized("Peer-Credentials konnten nicht gelesen werden")
        }
        var header = PeerCredHeader(version: 0, uid: 0)
        _ = storage.withUnsafeBytes { raw in
            memcpy(&header, raw.baseAddress, MemoryLayout<PeerCredHeader>.size)
        }
        guard header.version == 0 else {
            throw DaemonAPIError.unauthorized("Unbekannte Peer-Credential-Version")
        }
        return header.uid
    }

    static func bindSocket(_ fd: Int32, to url: URL) throws {
        guard var address = makeAddress(url) else {
            throw DaemonAPIError.ioError("Socket-Pfad ist zu lang")
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                Darwin.bind(fd, socketAddress, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            throw DaemonAPIError.ioError("Socket konnte nicht gebunden werden: \(String(cString: strerror(errno)))")
        }
    }

    static func connectSocket(_ fd: Int32, to url: URL) throws {
        guard var address = makeAddress(url) else {
            throw DaemonAPIError.ioError("Socket-Pfad ist zu lang")
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                Darwin.connect(fd, socketAddress, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            throw DaemonAPIError.unavailable(String(cString: strerror(errno)))
        }
    }

    private static func makeAddress(_ url: URL) -> sockaddr_un? {
        let path = Array(url.path.utf8)
        guard !path.isEmpty, path.count < 104 else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            memset(buffer.baseAddress, 0, buffer.count)
            for (index, byte) in path.enumerated() {
                buffer[index] = byte
            }
        }
        return address
    }

    private static func readExact(count: Int, from fd: Int32) throws -> Data {
        var result = Data()
        while result.count < count {
            try waitForEvent(Int16(POLLIN), on: fd)
            var buffer = [UInt8](repeating: 0, count: min(8192, count - result.count))
            let received = buffer.withUnsafeMutableBytes { raw in
                recv(fd, raw.baseAddress, raw.count, 0)
            }
            guard received > 0 else {
                throw DaemonAPIError.ioError(received == 0 ? "Verbindung geschlossen" : "Lesen fehlgeschlagen")
            }
            result.append(contentsOf: buffer.prefix(Int(received)))
        }
        return result
    }

    private static func writeAll(_ data: Data, to fd: Int32) throws {
        var offset = 0
        while offset < data.count {
            try waitForEvent(Int16(POLLOUT), on: fd)
            let written = data.withUnsafeBytes { raw -> Int in
                let pointer = raw.baseAddress!.advanced(by: offset)
                return send(fd, pointer, data.count - offset, 0)
            }
            guard written > 0 else {
                throw DaemonAPIError.ioError("Schreiben fehlgeschlagen")
            }
            offset += written
        }
    }

    private static func waitForEvent(_ event: Int16, on fd: Int32) throws {
        var descriptor = pollfd(fd: fd, events: event, revents: 0)
        let result = poll(&descriptor, 1, Int32(timeout * 1000))
        guard result > 0 else {
            throw DaemonAPIError.unavailable("Socket-Timeout")
        }
    }
}
