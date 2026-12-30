import Foundation
import Darwin

/// Minimal IPv4 CIDR helper (no external dependencies).
public struct Cidr4: Equatable, Sendable {
    public let address: UInt32
    public let prefix: Int

    public init?(_ string: String) {
        let parts = string.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let ip = Cidr4.parseIPv4(String(parts[0])),
              let prefix = Int(parts[1]),
              (0...32).contains(prefix)
        else { return nil }
        self.address = ip
        self.prefix = prefix
    }

    public init(address: UInt32, prefix: Int) {
        self.address = address
        self.prefix = prefix
    }

    public var mask: UInt32 {
        prefix == 0 ? 0 : UInt32.max << (32 - UInt32(prefix))
    }

    public var ip: String { Cidr4.formatIPv4(address) }

    public var netmask: String { Cidr4.formatIPv4(mask) }

    public var network: UInt32 { address & mask }

    public var broadcast: UInt32 { network | ~mask }

    public var networkAddress: String { Cidr4.formatIPv4(network) }

    /// `10.77.0.0/24`
    public var subnet: String { "\(networkAddress)/\(prefix)" }

    /// First/last usable host address inside this network. Point-to-point and
    /// single-address prefixes are not allocated to clients by this server.
    public var hostRange: ClosedRange<UInt32>? {
        if prefix >= 31 { return nil }
        let first = network + 1
        let last = broadcast - 1
        guard first <= last else { return nil }
        return first...last
    }

    public static func parseIPv4(_ string: String) -> UInt32? {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: UInt32 = 0
        for part in parts {
            guard let value = UInt32(part), value <= 255, String(value) == String(part) || part == "0" else {
                return nil
            }
            result = (result << 8) | value
        }
        return result
    }

    public static func formatIPv4(_ value: UInt32) -> String {
        "\((value >> 24) & 0xff).\((value >> 16) & 0xff).\((value >> 8) & 0xff).\(value & 0xff)"
    }
}

public struct PeerRuntime: Codable, Equatable, Sendable {
    public var publicKey: String
    public var endpoint: String
    public var allowedIPs: String
    public var latestHandshake: Date?
    public var rxBytes: UInt64
    public var txBytes: UInt64
}

public struct WireGuardRuntime: Codable, Equatable, Sendable {
    public var interface: String
    public var listenPort: Int
    public var publicKey: String
    public var peers: [PeerRuntime]
}

/// Where the endpoint host of peer profiles comes from.
public enum EndpointSource: String, Codable, Sendable {
    /// Explicit host configured in the settings.
    case manual
    /// Public IPv4 of the router, proven reachable from the internet.
    case publicIP
    /// Local IPv4 of this Mac, used while the public IP is not reachable.
    case localIP
    /// Configured DynDNS hostname (wins while DynDNS is enabled).
    case dyndns
    /// Fallback: the WireGuard address of the server (only works inside the tunnel).
    case wireguardIP

    public var label: String {
        switch self {
        case .manual: return "manuell"
        case .publicIP: return "öffentliche IP"
        case .localIP: return "lokale IP"
        case .dyndns: return "DynDNS"
        case .wireguardIP: return "WireGuard-IP"
        }
    }
}

/// Endpoint host (and port) written into peer profiles.
public struct ResolvedEndpoint: Equatable, Sendable {
    public var host: String
    public var port: Int
    public var source: EndpointSource

    public init(host: String, port: Int, source: EndpointSource) {
        self.host = host
        self.port = port
        self.source = source
    }
}

/// Result of the periodic public endpoint probe (part of the status snapshot, no secrets).
public struct EndpointInfo: Codable, Equatable, Sendable {
    /// Public IPv4 as seen from the internet, if determinable.
    public var publicIP: String?
    /// Local IPv4 of the primary network interface, if determinable.
    public var localIP: String?
    /// Name of the primary network interface (e.g. `en0`).
    public var interface: String?
    /// `true` when an external UDP probe reached the WireGuard port via the public IP.
    /// `nil` while unknown (probe not possible or not yet run).
    public var publicReachable: Bool?
    /// Short human-readable detail about the probe.
    public var detail: String?
    public var checkedAt: Date?
    /// UDP port for which `publicReachable` was actually measured.
    public var port: Int?

    public init(
        publicIP: String? = nil,
        localIP: String? = nil,
        interface: String? = nil,
        publicReachable: Bool? = nil,
        detail: String? = nil,
        checkedAt: Date? = nil,
        port: Int? = nil
    ) {
        self.publicIP = publicIP
        self.localIP = localIP
        self.interface = interface
        self.publicReachable = publicReachable
        self.detail = detail
        self.checkedAt = checkedAt
        self.port = port
    }
}

/// Renders WireGuard configuration files and parses `wg show dump` output.
public enum WireGuardConfig {
    public static let defaultAllowedIPs = "10.77.0.0/24"

    /// Default endpoint host for peer profiles when no public endpoint is configured:
    /// the server's WireGuard address (e.g. `10.77.0.1`).
    public static func defaultPeerEndpointHost(for settings: WireGuardSettings) -> String {
        Cidr4(settings.address)?.ip ?? "10.77.0.1"
    }

    /// Effective endpoint host used in peer profiles without probe results.
    public static func peerEndpointHost(for settings: WireGuardSettings) -> String {
        let explicit = settings.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicit.isEmpty { return explicit }
        return defaultPeerEndpointHost(for: settings)
    }

    /// Resolves the endpoint used in peer profiles:
    /// 1. DynDNS hostname while DynDNS is enabled,
    /// 2. manual endpoint from the settings, if set,
    /// 3. public IPv4 when it has been proven reachable from the internet,
    /// 4. local IPv4 of this Mac otherwise,
    /// 5. the server's WireGuard IP when nothing else is known.
    public static func resolveEndpoint(
        settings: WireGuardSettings,
        publicIP: String?,
        localIP: String?,
        publicReachable: Bool?,
        dynDNS: DynDNSSettings? = nil
    ) -> ResolvedEndpoint {
        let port = settings.listenPort
        if let dynDNS, dynDNS.enabled {
            let host = dynDNS.trimmedHostname
            if !host.isEmpty, isValidEndpointHost(host) {
                return ResolvedEndpoint(host: host, port: port, source: .dyndns)
            }
        }
        let explicit = settings.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicit.isEmpty {
            return ResolvedEndpoint(host: explicit, port: port, source: .manual)
        }
        if let publicIP, !publicIP.isEmpty, publicReachable == true {
            return ResolvedEndpoint(host: publicIP, port: port, source: .publicIP)
        }
        if let localIP, !localIP.isEmpty {
            return ResolvedEndpoint(host: localIP, port: port, source: .localIP)
        }
        return ResolvedEndpoint(host: defaultPeerEndpointHost(for: settings), port: port, source: .wireguardIP)
    }

    public static func resolveEndpoint(
        settings: WireGuardSettings,
        info: EndpointInfo?,
        dynDNS: DynDNSSettings? = nil
    ) -> ResolvedEndpoint {
        resolveEndpoint(
            settings: settings,
            publicIP: info?.publicIP,
            localIP: info?.localIP,
            publicReachable: info?.port == settings.listenPort ? info?.publicReachable : nil,
            dynDNS: dynDNS
        )
    }

    public static func isValidEndpointHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253 else { return false }
        let pattern = "^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$"
        return host.range(of: pattern, options: .regularExpression) != nil
    }

    /// DNS is rendered as a comma-separated list of IP addresses. Invalid values
    /// are rejected before they can become additional WireGuard directives.
    public static func isValidDNS(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        return trimmed.split(separator: ",", omittingEmptySubsequences: false).allSatisfy { part in
            let candidate = part.trimmingCharacters(in: .whitespaces)
            guard !candidate.isEmpty else { return false }
            var ipv4 = in_addr()
            var ipv6 = in6_addr()
            return inet_pton(AF_INET, candidate, &ipv4) == 1 || inet_pton(AF_INET6, candidate, &ipv6) == 1
        }
    }

    /// Prevents control characters in names from becoming config directives even
    /// when a caller bypasses state validation.
    private static func configComment(_ value: String) -> String {
        value.map { $0.isControlCharacter ? " " : String($0) }.joined()
    }

    /// Server configuration as written to `/etc/wireguard/wg0.conf`.
    /// Contains `Address` for human readers and wg-quick compatibility.
    public static func renderServerConf(_ state: DesiredState) -> String {
        var lines: [String] = []
        lines.append("# Managed by Rothwire Server. Changes will be overwritten.")
        lines.append("[Interface]")
        lines.append("Address = \(state.wireguard.address)")
        lines.append("PrivateKey = \(state.wireguard.privateKey)")
        lines.append("ListenPort = \(state.wireguard.listenPort)")
        appendServerPeers(state, to: &lines)
        return lines.joined(separator: "\n") + "\n"
    }

    /// The part `wg setconf` understands (no `Address` line).
    public static func renderSetconf(_ state: DesiredState) -> String {
        var lines: [String] = []
        lines.append("[Interface]")
        lines.append("PrivateKey = \(state.wireguard.privateKey)")
        lines.append("ListenPort = \(state.wireguard.listenPort)")
        appendServerPeers(state, to: &lines)
        return lines.joined(separator: "\n") + "\n"
    }

    private static func appendServerPeers(_ state: DesiredState, to lines: inout [String]) {
        for peer in state.peers {
            lines.append("")
            lines.append("[Peer]")
            lines.append("# \(configComment(peer.name))")
            lines.append("PublicKey = \(peer.publicKey)")
            if let psk = peer.presharedKey, !psk.isEmpty {
                lines.append("PresharedKey = \(psk)")
            }
            lines.append("AllowedIPs = \(peer.allowedIP)")
        }
    }

    /// Standard WireGuard client profile (importable by the official apps).
    /// Pass the resolved endpoint from the status snapshot so the profile uses the
    /// public IP when reachable and the local IP otherwise.
    public static func renderClientConf(
        _ state: DesiredState,
        peer: Peer,
        endpoint: ResolvedEndpoint? = nil
    ) -> String {
        let settings = state.wireguard
        let serverPublicKey = WireGuardKey.publicKey(fromPrivateKey: settings.privateKey) ?? "(ungültiger Server-Schlüssel)"
        let resolved = endpoint ?? resolveEndpoint(
            settings: settings,
            publicIP: nil,
            localIP: nil,
            publicReachable: nil,
            dynDNS: state.dynDNS
        )
        let endpointHost = resolved.host
        let subnet: String
        if let cidr = Cidr4(settings.address) {
            subnet = cidr.subnet
        } else {
            subnet = defaultAllowedIPs
        }
        var lines: [String] = []
        lines.append("[Interface]")
        lines.append("# \(configComment(peer.name))")
        lines.append("PrivateKey = \(peer.privateKey)")
        lines.append("Address = \(peer.address)/32")
        if !settings.dns.isEmpty, Self.isValidDNS(settings.dns) {
            lines.append("DNS = \(settings.dns)")
        }
        lines.append("")
        lines.append("[Peer]")
        lines.append("PublicKey = \(serverPublicKey)")
        if let psk = peer.presharedKey, !psk.isEmpty {
            lines.append("PresharedKey = \(psk)")
        }
        switch resolved.source {
        case .wireguardIP:
            lines.append("# Kein öffentlicher Endpoint gesetzt: Standard ist die WireGuard-IP \(endpointHost).")
        case .localIP:
            lines.append("# Automatischer Endpoint: lokale IP (öffentliche IP nicht erreichbar).")
        case .dyndns:
            lines.append("# Automatischer Endpoint: DynDNS-Hostname \(endpointHost).")
        case .publicIP, .manual:
            break
        }
        lines.append("Endpoint = \(endpointHost):\(resolved.port)")
        lines.append("AllowedIPs = \(subnet)")
        lines.append("PersistentKeepalive = 25")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Parses `wg show <interface> dump`.
    public static func parseDump(_ output: String) -> WireGuardRuntime? {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        guard let first = lines.first else { return nil }
        let head = first.components(separatedBy: "\t")
        guard head.count >= 3, let listenPort = Int(head[2]) else { return nil }
        let publicKey = head[1]
        var peers: [PeerRuntime] = []
        for line in lines.dropFirst() {
            let fields = line.components(separatedBy: "\t")
            guard fields.count >= 8 else { continue }
            let handshake = TimeInterval(fields[4]) ?? 0
            let rx = UInt64(fields[5]) ?? 0
            let tx = UInt64(fields[6]) ?? 0
            let latest: Date? = handshake > 0 ? Date(timeIntervalSince1970: handshake) : nil
            peers.append(PeerRuntime(
                publicKey: fields[0],
                endpoint: fields[2] == "(none)" ? "" : fields[2],
                allowedIPs: fields[3],
                latestHandshake: latest,
                rxBytes: rx,
                txBytes: tx
            ))
        }
        return WireGuardRuntime(interface: "", listenPort: listenPort, publicKey: publicKey, peers: peers)
    }

    /// Picks the lowest free client address (`.2` upwards) within the server subnet.
    public static func nextAvailableAddress(settings: WireGuardSettings, peers: [Peer]) -> String? {
        guard let cidr = Cidr4(settings.address) else { return nil }
        var used = Set<UInt32>()
        used.insert(cidr.address)
        for peer in peers {
            if let ip = Cidr4.parseIPv4(peer.address) { used.insert(ip) }
        }
        guard let range = cidr.hostRange else { return nil }
        var candidate = range.lowerBound
        while candidate <= range.upperBound {
            if !used.contains(candidate) {
                let formatted = Cidr4.formatIPv4(candidate)
                if formatted != cidr.ip { return formatted }
            }
            if candidate == UInt32.max { break }
            candidate += 1
        }
        return nil
    }
}

extension DesiredState {
    /// Adds a peer with a fresh key pair (and preshared key) and returns it.
    @discardableResult
    public mutating func addPeer(name: String, presharedKey: Bool = true, now: Date = Date()) throws -> Peer {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PeerError.emptyName }
        guard trimmed.count <= 64, !trimmed.contains(where: { $0.isNewline || $0.isControlCharacter }) else {
            throw PeerError.invalidName
        }
        if peers.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            throw PeerError.duplicateName(trimmed)
        }
        guard WireGuardKey.isValidPrivateKey(wireguard.privateKey) else { throw PeerError.missingServerKey }
        guard let address = WireGuardConfig.nextAvailableAddress(settings: wireguard, peers: peers) else {
            throw PeerError.noFreeAddress
        }
        guard let cidr = Cidr4(wireguard.address) else { throw PeerError.invalidAddress(wireguard.address) }
        _ = cidr
        let privateKey = WireGuardKey.generatePrivateKey()
        guard let publicKey = WireGuardKey.publicKey(fromPrivateKey: privateKey) else {
            throw PeerError.missingServerKey
        }
        let peer = Peer(
            name: trimmed,
            publicKey: publicKey,
            privateKey: privateKey,
            presharedKey: presharedKey ? WireGuardKey.generatePresharedKey() : nil,
            address: address,
            createdAt: now
        )
        peers.append(peer)
        return peer
    }

    public mutating func removePeer(id: UUID) {
        peers.removeAll { $0.id == id }
    }

    public func peer(named name: String) -> Peer? {
        peers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
}

private extension Character {
    var isControlCharacter: Bool {
        guard let scalar = unicodeScalars.first else { return false }
        return scalar.value < 0x20 || scalar.value == 0x7f
    }
}
