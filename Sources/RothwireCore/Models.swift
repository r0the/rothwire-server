import Foundation

/// Version of the whole project. Keep in sync with the VERSION file.
public let rothwireVersion = "0.6.17"

public enum Feature: String, Codable, CaseIterable, Sendable {
    case ssh
    case vnc
    case wireguard
    case opencode

    public var title: String {
        switch self {
        case .ssh: return "SSH"
        case .vnc: return "VNC"
        case .wireguard: return "WireGuard"
        case .opencode: return "OpenCode"
        }
    }
}

public struct FeatureFlags: Codable, Equatable, Sendable {
    public var ssh: Bool
    public var vnc: Bool
    public var wireguard: Bool
    /// Monitoring of the OpenCode background service on this Mac (observational only).
    public var opencode: Bool

    public init(ssh: Bool = false, vnc: Bool = false, wireguard: Bool = false, opencode: Bool = false) {
        self.ssh = ssh
        self.vnc = vnc
        self.wireguard = wireguard
        self.opencode = opencode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ssh = try c.decodeIfPresent(Bool.self, forKey: .ssh) ?? false
        vnc = try c.decodeIfPresent(Bool.self, forKey: .vnc) ?? false
        wireguard = try c.decodeIfPresent(Bool.self, forKey: .wireguard) ?? false
        opencode = try c.decodeIfPresent(Bool.self, forKey: .opencode) ?? false
    }

    public var anyEnabled: Bool { ssh || vnc || wireguard || opencode }

    public subscript(feature: Feature) -> Bool {
        get {
            switch feature {
            case .ssh: return ssh
            case .vnc: return vnc
            case .wireguard: return wireguard
            case .opencode: return opencode
            }
        }
        set {
            switch feature {
            case .ssh: ssh = newValue
            case .vnc: vnc = newValue
            case .wireguard: wireguard = newValue
            case .opencode: opencode = newValue
            }
        }
    }
}

public struct Peer: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    /// Public key of the client (the server side stores only this).
    public var publicKey: String
    /// Private key of the client, kept so the profile can be shown again.
    public var privateKey: String
    public var presharedKey: String?
    /// Client address inside the tunnel, e.g. "10.77.0.2".
    public var address: String
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        publicKey: String,
        privateKey: String,
        presharedKey: String? = nil,
        address: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.publicKey = publicKey
        self.privateKey = privateKey
        self.presharedKey = presharedKey
        self.address = address
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        publicKey = try c.decode(String.self, forKey: .publicKey)
        privateKey = try c.decode(String.self, forKey: .privateKey)
        presharedKey = try c.decodeIfPresent(String.self, forKey: .presharedKey)
        address = try c.decode(String.self, forKey: .address)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    /// `10.77.0.2/32` as used in the server's AllowedIPs.
    public var allowedIP: String { "\(address)/32" }

    /// File-system friendly name for exported profiles.
    public var slug: String { DesiredState.slug(for: name) }
}

public struct WireGuardSettings: Codable, Equatable, Sendable {
    /// Server private key (base64, 32 bytes).
    public var privateKey: String
    /// Server address inside the tunnel in CIDR notation.
    public var address: String
    public var listenPort: Int
    /// Public host name or IP of this server for client profiles. May be empty.
    public var endpoint: String
    /// Optional DNS server handed to clients. May be empty.
    public var dns: String

    public init(
        privateKey: String,
        address: String = "10.77.0.1/24",
        listenPort: Int = 51820,
        endpoint: String = "",
        dns: String = ""
    ) {
        self.privateKey = privateKey
        self.address = address
        self.listenPort = listenPort
        self.endpoint = endpoint
        self.dns = dns
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        privateKey = try c.decodeIfPresent(String.self, forKey: .privateKey) ?? ""
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? "10.77.0.1/24"
        listenPort = try c.decodeIfPresent(Int.self, forKey: .listenPort) ?? 51820
        endpoint = try c.decodeIfPresent(String.self, forKey: .endpoint) ?? ""
        dns = try c.decodeIfPresent(String.self, forKey: .dns) ?? ""
    }
}

public struct DesiredState: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var features: FeatureFlags
    public var users: [String]
    public var wireguard: WireGuardSettings
    public var peers: [Peer]
    public var dynDNS: DynDNSSettings
    /// Enables the stricter checks for an unattended Mac used only as a server:
    /// sleep must be disabled and FileVault must be off.
    public var pureServerMode: Bool

    public init(
        schemaVersion: Int = 1,
        features: FeatureFlags = FeatureFlags(),
        users: [String],
        wireguard: WireGuardSettings,
        peers: [Peer] = [],
        dynDNS: DynDNSSettings = DynDNSSettings(),
        pureServerMode: Bool = true
    ) {
        self.schemaVersion = schemaVersion
        self.features = features
        self.users = users
        self.wireguard = wireguard
        self.peers = peers
        self.dynDNS = dynDNS
        self.pureServerMode = pureServerMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        features = try c.decodeIfPresent(FeatureFlags.self, forKey: .features) ?? FeatureFlags()
        users = try c.decodeIfPresent([String].self, forKey: .users) ?? []
        wireguard = try c.decodeIfPresent(WireGuardSettings.self, forKey: .wireguard)
            ?? WireGuardSettings(privateKey: "")
        peers = try c.decodeIfPresent([Peer].self, forKey: .peers) ?? []
        dynDNS = try c.decodeIfPresent(DynDNSSettings.self, forKey: .dynDNS) ?? DynDNSSettings()
        pureServerMode = try c.decodeIfPresent(Bool.self, forKey: .pureServerMode) ?? true
    }

    /// Initial state for a fresh installation. Server keys are generated here.
    public static func initial(
        currentUser: String,
        users: [String]? = nil,
        enableAll: Bool = false,
        endpoint: String = "",
        pureServerMode: Bool = true
    ) -> DesiredState {
        DesiredState(
            features: FeatureFlags(ssh: enableAll, vnc: enableAll, wireguard: enableAll, opencode: enableAll),
            users: sanitizedUsers(users ?? [currentUser]),
            wireguard: WireGuardSettings(
                privateKey: WireGuardKey.generatePrivateKey(),
                address: "10.77.0.1/24",
                listenPort: 51820,
                endpoint: endpoint.trimmingCharacters(in: .whitespacesAndNewlines),
                dns: ""
            ),
            peers: [],
            pureServerMode: pureServerMode
        )
    }

    /// Trims, removes duplicates and drops invalid user names while keeping order.
    public static func sanitizedUsers(_ users: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in users {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidUserName(name), !seen.contains(name) else { continue }
            seen.insert(name)
            result.append(name)
        }
        return result
    }

    public static func isValidUserName(_ name: String) -> Bool {
        let pattern = "^[A-Za-z_][A-Za-z0-9_.-]{0,63}$"
        return name.range(of: pattern, options: .regularExpression) != nil
    }

    public static func slug(for name: String) -> String {
        let lowered = name.lowercased()
        let allowed = lowered.map { ch -> Character in
            if ch.isASCII, ch.isLetter || ch.isNumber { return ch }
            return "-"
        }
        let collapsed = String(allowed)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        return collapsed.isEmpty ? "peer" : collapsed
    }
}

public enum PeerError: Error, LocalizedError, Equatable {
    case emptyName
    case duplicateName(String)
    case invalidName
    case missingServerKey
    case noFreeAddress
    case invalidAddress(String)

    public var errorDescription: String? {
        switch self {
        case .emptyName: return "Name darf nicht leer sein"
        case .duplicateName(let name): return "Peer „\(name)“ existiert bereits"
        case .invalidName: return "Name enthält ungültige Zeichen"
        case .missingServerKey: return "Server-Schlüssel fehlt"
        case .noFreeAddress: return "Keine freie Adresse im Tunnelnetz mehr"
        case .invalidAddress(let value): return "Ungültige Tunneladresse: \(value)"
        }
    }
}

public enum StateValidationError: Error, LocalizedError, Equatable {
    case emptyUsers
    case invalidUserName(String)
    case invalidPrivateKey
    case invalidAddress(String)
    case invalidPort(Int)
    case invalidEndpoint(String)
    case invalidPeerName(String)
    case invalidDNS(String)
    case duplicatePeer(String)
    case invalidKeyPair(String)
    case invalidDynDNS(String)

    public var errorDescription: String? {
        switch self {
        case .emptyUsers: return "Mindestens einen Benutzer für SSH oder VNC angeben"
        case .invalidUserName(let name): return "Ungültiger Benutzername: \(name)"
        case .invalidPrivateKey: return "Ungültiger WireGuard-Schlüssel"
        case .invalidAddress(let value): return "Ungültige Tunneladresse: \(value)"
        case .invalidPort(let port): return "Ungültiger Port: \(port)"
        case .invalidEndpoint(let value): return "Ungültiger Endpoint: \(value)"
        case .invalidPeerName(let value): return "Ungültiger Peer-Name: \(value)"
        case .invalidDNS(let value): return "Ungültiger DNS-Wert: \(value)"
        case .duplicatePeer(let value): return "Doppelter Peer: \(value)"
        case .invalidKeyPair(let value): return "Public/Private-Key-Paar passt nicht: \(value)"
        case .invalidDynDNS(let problem): return "DynDNS: \(problem)"
        }
    }
}

extension DesiredState {
    /// Returns a normalized copy or throws when the state would be unsafe to apply.
    public func validated() throws -> DesiredState {
        var copy = self
        for user in users where !DesiredState.isValidUserName(user) {
            throw StateValidationError.invalidUserName(user)
        }
        copy.users = DesiredState.sanitizedUsers(users)
        if (copy.features.ssh || copy.features.vnc) && copy.users.isEmpty {
            throw StateValidationError.emptyUsers
        }
        guard WireGuardKey.isValidPrivateKey(wireguard.privateKey) else {
            throw StateValidationError.invalidPrivateKey
        }
        guard let cidr = Cidr4(wireguard.address) else {
            throw StateValidationError.invalidAddress(wireguard.address)
        }
        if !copy.peers.isEmpty && cidr.prefix >= 31 {
            throw StateValidationError.invalidAddress(wireguard.address)
        }
        guard (1...65535).contains(wireguard.listenPort) else {
            throw StateValidationError.invalidPort(wireguard.listenPort)
        }
        let endpoint = wireguard.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !endpoint.isEmpty && !WireGuardConfig.isValidEndpointHost(endpoint) {
            throw StateValidationError.invalidEndpoint(endpoint)
        }
        copy.wireguard.endpoint = endpoint
        let dns = wireguard.dns.trimmingCharacters(in: .whitespacesAndNewlines)
        guard WireGuardConfig.isValidDNS(dns) else {
            throw StateValidationError.invalidDNS(dns)
        }
        copy.wireguard.dns = dns
        copy.dynDNS.updateURL = dynDNS.trimmedUpdateURL
        copy.dynDNS.username = dynDNS.trimmedUsername
        copy.dynDNS.password = dynDNS.password
        copy.dynDNS.hostname = dynDNS.trimmedHostname
        if let problem = copy.dynDNS.validationError {
            throw StateValidationError.invalidDynDNS(problem)
        }
        var addresses = Set<UInt32>()
        var ids = Set<UUID>()
        var names = Set<String>()
        var publicKeys = Set<String>()
        for index in copy.peers.indices {
            let peer = copy.peers[index]
            let name = peer.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 64,
                  !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
                throw StateValidationError.invalidPeerName(peer.name)
            }
            copy.peers[index].name = name
            guard let peerCIDR = Cidr4(peer.address + "/32") else {
                throw StateValidationError.invalidAddress(peer.address)
            }
            let address = peerCIDR.address
            guard address >= cidr.network, address <= cidr.broadcast,
                  address != cidr.address, address != cidr.network, address != cidr.broadcast else {
                throw StateValidationError.invalidAddress(peer.address)
            }
            guard !addresses.contains(address) else {
                throw StateValidationError.duplicatePeer("Adresse \(peer.address)")
            }
            guard !ids.contains(peer.id) else {
                throw StateValidationError.duplicatePeer("ID \(peer.id.uuidString)")
            }
            let normalizedName = name.lowercased()
            guard !names.contains(normalizedName) else {
                throw StateValidationError.duplicatePeer("Name \(name)")
            }
            guard WireGuardKey.isValidKey(peer.publicKey), WireGuardKey.isValidKey(peer.privateKey) else {
                throw StateValidationError.invalidPrivateKey
            }
            guard WireGuardKey.publicKey(fromPrivateKey: peer.privateKey) == peer.publicKey else {
                throw StateValidationError.invalidKeyPair(peer.name)
            }
            guard !publicKeys.contains(peer.publicKey) else {
                throw StateValidationError.duplicatePeer("Public Key \(peer.name)")
            }
            if let psk = peer.presharedKey, !WireGuardKey.isValidKey(psk) {
                throw StateValidationError.invalidPrivateKey
            }
            addresses.insert(address)
            ids.insert(peer.id)
            names.insert(normalizedName)
            publicKeys.insert(peer.publicKey)
        }
        return copy
    }
}
