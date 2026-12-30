import Foundation
import CryptoKit

/// Reads and writes the desired state (JSON, `0600`, root-owned in the daemon).
public struct StateStore: Sendable {
    public let paths: RothwirePaths

    public init(paths: RothwirePaths) {
        self.paths = paths
    }

    public func exists() -> Bool {
        FileManager.default.fileExists(atPath: paths.stateFileURL.path)
    }

    /// Returns `nil` when no state file exists yet.
    public func load() throws -> DesiredState? {
        guard FileManager.default.fileExists(atPath: paths.stateFileURL.path) else { return nil }
        let data = try Data(contentsOf: paths.stateFileURL)
        return try StateStore.decode(data)
    }

    public func save(_ state: DesiredState) throws {
        let normalized = try state.validated()
        let data = try StateStore.encode(normalized)
        try FileManager.default.createDirectory(
            at: paths.stateDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: paths.stateDirectory.path)
        let url = paths.stateFileURL
        let temp = paths.stateDirectory.appendingPathComponent(".state.json.tmp-\(UUID().uuidString)")
        try data.write(to: temp, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: url)
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Touches the state file so the daemon re-runs its checks and repairs.
    public func touch() throws {
        guard FileManager.default.fileExists(atPath: paths.stateFileURL.path) else { return }
        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: paths.stateFileURL.path)
    }

    public static func encode(_ state: DesiredState) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(state)
    }

    public static func decode(_ data: Data) throws -> DesiredState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(DesiredState.self, from: data)
    }

    /// Opaque revision of the exact stored representation. API clients use it for
    /// compare-and-swap updates without exposing another persistent metadata file.
    public static func revision(for data: Data) -> String {
        Data(SHA256.hash(data: data)).base64EncodedString()
    }
}
