import Foundation

/// Host and port of the OpenCode background service. The password in
/// `service.json` is never read into this model.
public struct OpenCodeServiceConfig: Codable, Equatable, Sendable {
    public var host: String
    public var port: Int

    public init(host: String = OpenCode.defaultHost, port: Int) {
        self.host = host
        self.port = port
    }

    public var urlString: String { "http://\(host):\(port)" }
}

/// Helpers around the OpenCode background service (`opencode serve --service`).
/// Rothwire Server only monitors the service; it is installed and managed by OpenCode.
public enum OpenCode {
    public static let serviceLabel = "ai.opencode.service"
    public static let defaultHost = "127.0.0.1"
    public static let processPattern = "opencode serve --service"

    public static func launchAgentURL(home: URL) -> URL {
        home.appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(serviceLabel).plist")
    }

    public static func serviceConfigURL(home: URL) -> URL {
        home.appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("opencode", isDirectory: true)
            .appendingPathComponent("service.json")
    }

    /// Parses the service configuration. Only `hostname` and `port` are used.
    public static func parseServiceConfig(_ data: Data) -> OpenCodeServiceConfig? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let port = intValue(object["port"]),
              (1...65535).contains(port)
        else { return nil }
        let rawHost = (object["hostname"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let host = rawHost.isEmpty ? defaultHost : rawHost
        return OpenCodeServiceConfig(host: host, port: port)
    }

    public static func loadServiceConfig(home: URL) -> OpenCodeServiceConfig? {
        guard let data = try? Data(contentsOf: serviceConfigURL(home: home)) else { return nil }
        return parseServiceConfig(data)
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }
}
