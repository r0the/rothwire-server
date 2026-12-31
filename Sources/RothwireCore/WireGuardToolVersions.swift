import Foundation

/// Version information for a tool shipped in the app bundle.
public struct WireGuardToolVersion: Equatable, Sendable {
    public let name: String
    public let version: String

    public init(name: String, version: String) {
        self.name = name
        self.version = version
    }

    public var displayName: String {
        name == "wireguard-tools" ? "wireguard-tools (wg)" : name
    }
}

/// Reads the version manifest shipped beside the bundled WireGuard tools.
public enum WireGuardToolVersions {
    public static func load(from toolsDirectory: URL? = nil) -> [WireGuardToolVersion] {
        let directory = toolsDirectory
            ?? Bundle.main.resourceURL?.appendingPathComponent("tools", isDirectory: true)
        guard let directory,
              let text = try? String(
                  contentsOf: directory.appendingPathComponent("VERSIONS"),
                  encoding: .utf8
              ) else {
            return []
        }
        return parse(text)
    }

    public static func parse(_ text: String) -> [WireGuardToolVersion] {
        var result: [WireGuardToolVersion] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let tokens = rawLine.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard tokens.count >= 2,
                  tokens[0] == "wireguard-go" || tokens[0] == "wireguard-tools",
                  isVersion(tokens[1]) else { continue }
            result.append(WireGuardToolVersion(name: tokens[0], version: tokens[1]))
        }
        return result
    }

    private static func isVersion(_ value: String) -> Bool {
        value.range(
            of: #"^v?[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9.-]+)?$"#,
            options: .regularExpression
        ) != nil
    }
}
