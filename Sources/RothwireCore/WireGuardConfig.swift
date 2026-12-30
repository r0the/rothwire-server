import Foundation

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

    /// First/last usable host offset inside this network.
    public var hostRange: ClosedRange<UInt32> {
        if prefix >= 31 { return 1...1 }
        let first = network + 1
        let last = broadcast - 1
        return first...max(first, last)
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

/// Renders WireGuard configuration files and parses `wg show dump` output.
public enum WireGuardConfig {
    public static let defaultAllowedIPs = "10.77.0.0/24"

    /// Default endpoint host for peer profiles when no public endpoint is configured:
    /// the server's WireGuard address (e.g. `10.77.0.1`).
    public static func defaultPeerEndpointHost(for settings: WireGuardSettings) -> String {
        Cidr4(settings.address)?.ip ?? "10.77.0.1"
    }

    /// Effective endpoint host used in peer profiles.
    public static func peerEndpointHost(for settings: WireGuardSettings) -> String {
        let explicit = settings.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicit.isEmpty { return explicit }
        return defaultPeerEndpointHost(for: settings)
    }

    public static func isValidEndpointHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253 else { return false }
        let pattern = "^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$"
        return host.range(of: pattern, options: .regularExpression) != nil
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
            lines.append("# \(peer.name)")
            lines.append("PublicKey = \(peer.publicKey)")
            if let psk = peer.presharedKey, !psk.isEmpty {
                lines.append("PresharedKey = \(psk)")
            }
            lines.append("AllowedIPs = \(peer.allowedIP)")
        }
    }

    /// Standard WireGuard client profile (importable by the official apps).
    public static func renderClientConf(_ state: DesiredState, peer: Peer) -> String {
        let settings = state.wireguard
        let serverPublicKey = WireGuardKey.publicKey(fromPrivateKey: settings.privateKey) ?? "(ungültiger Server-Schlüssel)"
        let endpointHost = peerEndpointHost(for: settings)
        let subnet: String
        if let cidr = Cidr4(settings.address) {
            subnet = cidr.subnet
        } else {
            subnet = defaultAllowedIPs
        }
        var lines: [String] = []
        lines.append("[Interface]")
        lines.append("# \(peer.name)")
        lines.append("PrivateKey = \(peer.privateKey)")
        lines.append("Address = \(peer.address)/32")
        if !settings.dns.isEmpty {
            lines.append("DNS = \(settings.dns)")
        }
        lines.append("")
        lines.append("[Peer]")
        lines.append("PublicKey = \(serverPublicKey)")
        if let psk = peer.presharedKey, !psk.isEmpty {
            lines.append("PresharedKey = \(psk)")
        }
        if settings.endpoint.isEmpty {
            lines.append("# Kein öffentlicher Endpoint gesetzt: Standard ist die WireGuard-IP \(endpointHost).")
        }
        lines.append("Endpoint = \(endpointHost):\(settings.listenPort)")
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
        let range = cidr.hostRange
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
