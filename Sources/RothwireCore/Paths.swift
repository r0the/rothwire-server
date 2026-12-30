import Foundation

/// All file system locations used by the tool. Tests override individual
/// fields to point at temporary directories.
public struct RothwirePaths: Sendable {
    public static let systemStateDirectory = URL(
        fileURLWithPath: "/Library/Application Support/Rothwire Server/state",
        isDirectory: true
    )

    public var stateDirectory: URL
    public var statusDirectory: URL
    public var toolsDirectory: URL
    public var wireguardDirectory: URL
    public var sshConfigDirectory: URL
    public var sshMainConfigURL: URL
    public var runDirectory: URL
    /// UID of the state owner, used for per-user services such as OpenCode.
    /// Daemon API authorization is separately based on macOS admin-group membership.
    public var stateOwnerUID: uid_t
    /// Home of the state owner, used for per-user services such as OpenCode.
    public var userHomeDirectory: URL

    public init(
        stateDirectory: URL,
        statusDirectory: URL = URL(fileURLWithPath: "/Library/Application Support/Rothwire Server", isDirectory: true),
        toolsDirectory: URL = URL(fileURLWithPath: "/Library/PrivilegedHelperTools/rothwire-server/tools", isDirectory: true),
        wireguardDirectory: URL = URL(fileURLWithPath: "/etc/wireguard", isDirectory: true),
        sshConfigDirectory: URL = URL(fileURLWithPath: "/etc/ssh/sshd_config.d", isDirectory: true),
        sshMainConfigURL: URL = URL(fileURLWithPath: "/etc/ssh/sshd_config"),
        runDirectory: URL = URL(fileURLWithPath: "/var/run/wireguard", isDirectory: true),
        stateOwnerUID: uid_t = geteuid(),
        userHomeDirectory: URL? = nil
    ) {
        self.stateDirectory = stateDirectory
        self.statusDirectory = statusDirectory
        self.toolsDirectory = toolsDirectory
        self.wireguardDirectory = wireguardDirectory
        self.sshConfigDirectory = sshConfigDirectory
        self.sshMainConfigURL = sshMainConfigURL
        self.runDirectory = runDirectory
        self.stateOwnerUID = stateOwnerUID
        self.userHomeDirectory = userHomeDirectory ?? FileManager.default.homeDirectoryForCurrentUser
    }

    /// Paths for the current user's API identity and the system-wide state/status files.
    public static func `default`(home: URL? = nil) -> RothwirePaths {
        RothwirePaths(
            stateDirectory: systemStateDirectory,
            stateOwnerUID: geteuid(),
            userHomeDirectory: home ?? FileManager.default.homeDirectoryForCurrentUser
        )
    }

    public var stateFileURL: URL { stateDirectory.appendingPathComponent("state.json") }
    public var statusFileURL: URL { statusDirectory.appendingPathComponent("status.json") }
    public var wireguardConfigURL: URL { wireguardDirectory.appendingPathComponent("wg0.conf") }
    public var sshDropInURL: URL { sshConfigDirectory.appendingPathComponent("300-rothwire-server.conf") }
    public var nameFileURL: URL { runDirectory.appendingPathComponent("rothwire-server.name") }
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
