import Foundation

/// All file system locations used by the tool. Tests override individual
/// fields to point at temporary directories.
public struct RothwirePaths: Sendable {
    public var stateDirectory: URL
    public var statusDirectory: URL
    public var toolsDirectory: URL
    public var wireguardDirectory: URL
    public var sshConfigDirectory: URL
    public var sshMainConfigURL: URL
    public var runDirectory: URL

    public init(
        stateDirectory: URL,
        statusDirectory: URL = URL(fileURLWithPath: "/Library/Application Support/Rothwire Server", isDirectory: true),
        toolsDirectory: URL = URL(fileURLWithPath: "/Library/PrivilegedHelperTools/rothwire-server/tools", isDirectory: true),
        wireguardDirectory: URL = URL(fileURLWithPath: "/etc/wireguard", isDirectory: true),
        sshConfigDirectory: URL = URL(fileURLWithPath: "/etc/ssh/sshd_config.d", isDirectory: true),
        sshMainConfigURL: URL = URL(fileURLWithPath: "/etc/ssh/sshd_config"),
        runDirectory: URL = URL(fileURLWithPath: "/var/run/wireguard", isDirectory: true)
    ) {
        self.stateDirectory = stateDirectory
        self.statusDirectory = statusDirectory
        self.toolsDirectory = toolsDirectory
        self.wireguardDirectory = wireguardDirectory
        self.sshConfigDirectory = sshConfigDirectory
        self.sshMainConfigURL = sshMainConfigURL
        self.runDirectory = runDirectory
    }

    /// Paths for the current user's state and the system-wide status file.
    public static func `default`(home: URL? = nil) -> RothwirePaths {
        let base = home ?? FileManager.default.homeDirectoryForCurrentUser
        let stateDirectory = base
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Rothwire Server", isDirectory: true)
        return RothwirePaths(stateDirectory: stateDirectory)
    }

    public var stateFileURL: URL { stateDirectory.appendingPathComponent("state.json") }
    public var statusFileURL: URL { statusDirectory.appendingPathComponent("status.json") }
    public var wireguardConfigURL: URL { wireguardDirectory.appendingPathComponent("wg0.conf") }
    public var sshDropInURL: URL { sshConfigDirectory.appendingPathComponent("300-rothwire-server.conf") }
    public var nameFileURL: URL { runDirectory.appendingPathComponent("rothwire-server.name") }

    /// Home directory of the user owning the state (`~/Library/Application Support/Rothwire Server`).
    public var userHomeDirectory: URL {
        let components = stateDirectory.standardizedFileURL.pathComponents
        if components.count > 3, Array(components.suffix(3)) == ["Library", "Application Support", "Rothwire Server"] {
            return URL(fileURLWithPath: NSString.path(withComponents: Array(components.dropLast(3))))
        }
        return stateDirectory.deletingLastPathComponent()
    }
}

public struct ToolPaths: Sendable {
    public var wireguardGo: URL
    public var wg: URL

    public init(directory: URL) {
        self.wireguardGo = directory.appendingPathComponent("wireguard-go")
        self.wg = directory.appendingPathComponent("wg")
    }

    public var missingTools: [String] {
        var missing: [String] = []
        for url in [wireguardGo, wg] {
            if !FileManager.default.isExecutableFile(atPath: url.path) {
                missing.append(url.lastPathComponent)
            }
        }
        return missing
    }
}
