import Foundation

/// Configuration for a DynDNS update (DynDNS2 style with Basic auth, or a
/// custom update URL with `{hostname}` / `{ip}` placeholders).
public struct DynDNSSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var updateURL: String
    public var username: String
    public var password: String
    public var hostname: String

    public init(
        enabled: Bool = false,
        updateURL: String = "",
        username: String = "",
        password: String = "",
        hostname: String = ""
    ) {
        self.enabled = enabled
        self.updateURL = updateURL
        self.username = username
        self.password = password
        self.hostname = hostname
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        updateURL = try c.decodeIfPresent(String.self, forKey: .updateURL) ?? ""
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
        hostname = try c.decodeIfPresent(String.self, forKey: .hostname) ?? ""
    }

    public var trimmedUpdateURL: String { updateURL.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var trimmedUsername: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var trimmedHostname: String { hostname.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var usesPlaceholders: Bool {
        let url = trimmedUpdateURL
        return url.contains("{hostname}") || url.contains("{ip}")
    }

    /// Host part of the update URL, for display without leaking query tokens.
    public var displayUpdateHost: String {
        guard let components = URLComponents(string: trimmedUpdateURL),
              let host = components.host, !host.isEmpty else { return "Update-URL" }
        return host
    }

    /// Human-readable problem while enabled, `nil` when the configuration can be used.
    public var validationError: String? {
        guard enabled else { return nil }
        let url = trimmedUpdateURL
        if url.isEmpty { return "Update-URL fehlt" }
        guard let components = URLComponents(string: url),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let urlHost = components.host, !urlHost.isEmpty,
              !url.contains(" ") else {
            return "Ungültige Update-URL (http oder https erwartet)"
        }
        let host = trimmedHostname
        if host.isEmpty { return "Hostname fehlt" }
        if !WireGuardConfig.isValidEndpointHost(host) { return "Ungültiger Hostname" }
        if trimmedUsername.count > 256 || password.count > 256 { return "Benutzername oder Passwort zu lang" }
        return nil
    }
}

/// Last DynDNS update result, published in the status snapshot (never contains credentials).
public struct DynDNSStatus: Codable, Equatable, Sendable {
    public var hostname: String
    public var lastAttemptAt: Date?
    public var lastSuccessAt: Date?
    public var ip: String?
    public var ok: Bool?
    public var message: String?

    public init(
        hostname: String,
        lastAttemptAt: Date? = nil,
        lastSuccessAt: Date? = nil,
        ip: String? = nil,
        ok: Bool? = nil,
        message: String? = nil
    ) {
        self.hostname = hostname
        self.lastAttemptAt = lastAttemptAt
        self.lastSuccessAt = lastSuccessAt
        self.ip = ip
        self.ok = ok
        self.message = message
    }
}

/// Performs a DynDNS update with `curl`. Credentials and a token-bearing URL are
/// passed through curl's stdin config (`-K -`), never via command-line arguments.
public struct DynDNSUpdater: Sendable {
    public let runner: CommandRunning

    public init(runner: CommandRunning) {
        self.runner = runner
    }

    public func update(settings: DynDNSSettings, ip: String) -> (ok: Bool, message: String) {
        let host = settings.trimmedHostname
        var url = settings.trimmedUpdateURL
        var arguments = ["-fsS", "-m", "10", "-K", "-"]
        if settings.usesPlaceholders {
            url = url.replacingOccurrences(of: "{hostname}", with: host)
                .replacingOccurrences(of: "{ip}", with: ip)
        } else {
            arguments += ["--get", "--data-urlencode", "hostname=\(host)", "--data-urlencode", "myip=\(ip)"]
        }
        var config = "url = \"\(Self.escapeConfigValue(url))\"\n"
        let user = settings.trimmedUsername
        if !user.isEmpty || !settings.password.isEmpty {
            config += "user = \"\(Self.escapeConfigValue("\(user):\(settings.password)"))\"\n"
        }
        let result = runner.run("/usr/bin/curl", arguments, input: Data(config.utf8), timeout: 12)
        guard result.ok else {
            return (false, "Update fehlgeschlagen (curl Exit \(result.exitCode))")
        }
        let body = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = Self.shortResponse(body)
        let firstToken = body.lowercased().split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map(String.init) ?? ""
        let failureTokens: Set<String> = ["ko", "badauth", "badagent", "nohost", "abuse", "911", "dnserr", "notfqdn"]
        if failureTokens.contains(firstToken) || body.lowercased().hasPrefix("ko") {
            return (false, "Anbieter meldet: \(summary)")
        }
        return (true, summary.isEmpty ? "aktualisiert" : summary)
    }

    static func escapeConfigValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    static func shortResponse(_ body: String) -> String {
        let firstLine = body.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        return String(trimmed.prefix(80))
    }
}
