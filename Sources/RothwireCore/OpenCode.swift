import Foundation

/// Helpers around the OpenCode background service (`opencode serve --service`).
/// Rothwire Server only monitors the service; it is installed and managed by OpenCode.
public enum OpenCode {
    public static let serviceLabel = "ai.opencode.service"
    public static let defaultHost = "127.0.0.1"
    /// Documented default port of the shared background service on macOS, Linux
    /// and WSL (Windows uses 28894). Rothwire does not read OpenCode's config file.
    public static let defaultPort = 49374
    public static let processPattern = "opencode serve --service"

    public static var defaultURLString: String { "http://\(defaultHost):\(defaultPort)" }

    public static func launchAgentURL(home: URL) -> URL {
        home.appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(serviceLabel).plist")
    }
}
