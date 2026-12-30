import Foundation

public enum SecureFileWriterError: Error, LocalizedError {
    case couldNotCreateTemporaryFile(String)

    public var errorDescription: String? {
        switch self {
        case .couldNotCreateTemporaryFile(let path): return "Temporäre Datei konnte nicht sicher erstellt werden: \(path)"
        }
    }
}

/// Writes a file through a private temporary file and verifies its final mode.
/// When running as root, the activated file is also root:wheel.
public enum SecureFileWriter {
    public static func write(data: Data, to url: URL) throws {
        let fm = FileManager.default
        let temp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        var activated = false
        defer {
            if fm.fileExists(atPath: temp.path) {
                try? fm.removeItem(at: temp)
            }
        }
        guard fm.createFile(
            atPath: temp.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw SecureFileWriterError.couldNotCreateTemporaryFile(temp.path)
        }
        try secureAttributes(of: temp)
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: temp)
        } else {
            try fm.moveItem(at: temp, to: url)
        }
        activated = true
        do {
            try secureAttributes(of: url)
        } catch {
            // Never leave a newly activated secret file with unsafe permissions.
            if activated { try? fm.removeItem(at: url) }
            throw error
        }
    }

    private static func secureAttributes(of url: URL) throws {
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        if geteuid() == 0 {
            attributes[.ownerAccountID] = 0
            attributes[.groupOwnerAccountID] = 0
        }
        try FileManager.default.setAttributes(attributes, ofItemAtPath: url.path)
    }
}
