import Foundation

public enum CheckState: String, Codable, Sendable, Comparable {
    case disabled
    case ok
    case info
    case warning
    case error

    private var rank: Int {
        switch self {
        case .disabled: return 0
        case .ok: return 1
        case .info: return 2
        case .warning: return 3
        case .error: return 4
        }
    }

    public static func < (lhs: CheckState, rhs: CheckState) -> Bool {
        lhs.rank < rhs.rank
    }
}

public struct CheckResult: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var category: String
    public var title: String
    public var feature: Feature?
    public var state: CheckState
    public var desired: String
    public var actual: String
    public var hint: String?
    public var canFix: Bool

    public init(
        id: String,
        category: String,
        title: String,
        feature: Feature? = nil,
        state: CheckState,
        desired: String,
        actual: String,
        hint: String? = nil,
        canFix: Bool = false
    ) {
        self.id = id
        self.category = category
        self.title = title
        self.feature = feature
        self.state = state
        self.desired = desired
        self.actual = actual
        self.hint = hint
        self.canFix = canFix
    }
}

public struct DaemonInfo: Codable, Equatable, Sendable {
    public var version: String
    public var pid: Int32
    public var startedAt: Date
    public var checkInterval: Double

    public init(version: String, pid: Int32, startedAt: Date, checkInterval: Double) {
        self.version = version
        self.pid = pid
        self.startedAt = startedAt
        self.checkInterval = checkInterval
    }
}

public struct ReconcileInfo: Codable, Equatable, Sendable {
    public var at: Date
    public var changes: [String]
    public var errors: [String]

    public init(at: Date, changes: [String], errors: [String]) {
        self.at = at
        self.changes = changes
        self.errors = errors
    }
}

public struct Event: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var at: Date
    public var message: String
    public var isError: Bool

    public init(id: UUID = UUID(), at: Date = Date(), message: String, isError: Bool = false) {
        self.id = id
        self.at = at
        self.message = message
        self.isError = isError
    }
}

public struct StatusSnapshot: Codable, Equatable, Sendable {
    public var generatedAt: Date
    public var daemon: DaemonInfo
    public var stateLoaded: Bool
    public var stateError: String?
    public var checks: [CheckResult]
    public var recentEvents: [Event]
    public var latestReconcile: ReconcileInfo?
    public var wireguard: WireGuardRuntime?
    /// Public/local IP and reachability probe for the peer endpoint.
    public var endpoint: EndpointInfo?
    /// Last DynDNS update result (no credentials).
    public var dyndns: DynDNSStatus?
    /// Revision of the desired state used for this snapshot.
    public var stateRevision: String?

    public init(
        generatedAt: Date,
        daemon: DaemonInfo,
        stateLoaded: Bool,
        stateError: String? = nil,
        checks: [CheckResult],
        recentEvents: [Event] = [],
        latestReconcile: ReconcileInfo? = nil,
        wireguard: WireGuardRuntime? = nil,
        endpoint: EndpointInfo? = nil,
        dyndns: DynDNSStatus? = nil,
        stateRevision: String? = nil
    ) {
        self.generatedAt = generatedAt
        self.daemon = daemon
        self.stateLoaded = stateLoaded
        self.stateError = stateError
        self.checks = checks
        self.recentEvents = recentEvents
        self.latestReconcile = latestReconcile
        self.wireguard = wireguard
        self.endpoint = endpoint
        self.dyndns = dyndns
        self.stateRevision = stateRevision
    }

    /// Worst state among active (non-disabled) checks.
    public var overallState: CheckState {
        let active = checks.filter { $0.state != .disabled }
        return active.map(\.state).max() ?? .ok
    }

    public func checks(for feature: Feature) -> [CheckResult] {
        checks.filter { $0.feature == feature && $0.state != .disabled }
    }

    public func check(id: String) -> CheckResult? {
        checks.first { $0.id == id }
    }

    public var errorCount: Int { checks.filter { $0.state == .error }.count }
    public var warningCount: Int { checks.filter { $0.state == .warning }.count }
}

public struct StatusStore: Sendable {
    public let paths: RothwirePaths

    public init(paths: RothwirePaths) {
        self.paths = paths
    }

    public func load() -> StatusSnapshot? {
        guard let data = try? Data(contentsOf: paths.statusFileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(StatusSnapshot.self, from: data)
    }

    /// Atomic write with mode 0644 (no secrets in the snapshot).
    public func save(_ snapshot: StatusSnapshot) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        try FileManager.default.createDirectory(
            at: paths.statusDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755]
        )
        let url = paths.statusFileURL
        let temp = paths.statusDirectory.appendingPathComponent(".status.json.tmp-\(UUID().uuidString)")
        try data.write(to: temp, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: temp.path)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: url)
        }
    }
}
