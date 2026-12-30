import Foundation

/// Probes the network environment for the peer endpoint:
/// - public IPv4 via external HTTPS services,
/// - local IPv4 and interface of the default route,
/// - whether the WireGuard UDP port is reachable through the public IP
///   (an external UDP probe service sends a datagram; a packet capture verifies
///   that it arrives on the WireGuard port — port forwarding is set up manually
///   in the router).
public struct PublicEndpointProbe: Sendable {
    public let runner: CommandRunning

    public init(runner: CommandRunning) {
        self.runner = runner
    }

    static let publicIPServices = [
        "https://api.ipify.org",
        "https://ifconfig.me/ip",
        "https://icanhazip.com",
    ]

    static let udpProbeService = "https://check-host.net/check-udp"

    // MARK: - Public IP

    /// First valid public IPv4 answering the lookup, if any.
    public func publicIPv4() -> String? {
        for url in Self.publicIPServices {
            let result = runner.run("/usr/bin/curl", ["-4", "-fsS", "-m", "4", url], timeout: 7)
            guard result.ok else { continue }
            let value = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.isPublicIPv4(value) { return value }
        }
        return nil
    }

    /// `true` for routable IPv4 addresses outside RFC 1918, loopback and link-local.
    public static func isPublicIPv4(_ value: String) -> Bool {
        guard let ip = Cidr4.parseIPv4(value) else { return false }
        let first = (ip >> 24) & 0xff
        let second = (ip >> 16) & 0xff
        if first == 0 || first == 10 || first == 127 || first >= 224 { return false }
        if first == 169 && second == 254 { return false }
        if first == 172 && (16...31).contains(second) { return false }
        if first == 192 && second == 168 { return false }
        return true
    }

    // MARK: - Local IP

    /// IPv4 address and interface of the default route (e.g. `en0`, `192.168.1.20`).
    public func localIPv4() -> (interface: String, address: String)? {
        let route = runner.run("/sbin/route", ["-n", "get", "default"], timeout: 3)
        if route.ok, let interface = Self.parseDefaultInterface(route.stdout), Self.isUsableInterface(interface),
           let address = address(of: interface) {
            return (interface, address)
        }
        for candidate in ["en0", "en1", "en2"] {
            if let address = address(of: candidate) {
                return (candidate, address)
            }
        }
        return nil
    }

    static func parseDefaultInterface(_ output: String) -> String? {
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("interface:") else { continue }
            let value = trimmed.dropFirst("interface:".count).trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { return value }
        }
        return nil
    }

    static func isUsableInterface(_ name: String) -> Bool {
        let excluded = ["utun", "lo", "gif", "stf", "bridge", "ap", "awdl", "llw", "nan", "p2p"]
        if excluded.contains(where: { name == $0 || name.hasPrefix($0) }) { return false }
        return name.range(of: "^[A-Za-z][A-Za-z0-9]*$", options: .regularExpression) != nil
    }

    private func address(of interface: String) -> String? {
        let result = runner.run("/usr/sbin/ipconfig", ["getifaddr", interface], timeout: 3)
        guard result.ok else { return nil }
        let value = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ip = Cidr4.parseIPv4(value) else { return nil }
        return Cidr4.formatIPv4(ip)
    }

    // MARK: - Reachability through the public IP

    /// Sends an external UDP probe to `publicIP:port` and watches the interface for
    /// its arrival. Only works with root (packet capture) and when the router
    /// forwards the UDP port to this Mac.
    public func probePublicReachability(
        publicIP: String,
        port: Int,
        interface: String,
        localIP: String? = nil
    ) -> (reachable: Bool, detail: String) {
        guard Self.isPublicIPv4(publicIP),
              (1...65535).contains(port),
              interface.range(of: "^[A-Za-z][A-Za-z0-9]*$", options: .regularExpression) != nil
        else {
            return (false, "ungültige Probe-Parameter")
        }
        var destinationFilter = "dst host \(publicIP)"
        if let localIP {
            guard let ip = Cidr4.parseIPv4(localIP) else {
                return (false, "ungültige Probe-Parameter")
            }
            // Router port forwarding normally changes the destination to the
            // Mac's local address instead of preserving the public address.
            destinationFilter = "(dst host \(publicIP) or dst host \(Cidr4.formatIPv4(ip)))"
        }
        let script = """
        cap=$(mktemp "${TMPDIR:-/tmp}/rothwire-wgprobe.XXXXXX") || exit 1
        /usr/sbin/tcpdump -n -q -t -l -i \(interface) -c 1 'udp and dst port \(port) and \(destinationFilter) and not src net 192.168.0.0/16 and not src net 10.0.0.0/8 and not src net 172.16.0.0/12' >"$cap" 2>/dev/null &
        tp=$!
        sleep 0.3
        probe_ok=0
        if /usr/bin/curl -fsS -m 3 -H 'Accept: application/json' '\(Self.udpProbeService)?host=\(publicIP):\(port)&max_nodes=2' >/dev/null 2>&1; then
            probe_ok=1
        fi
        n=0
        while [ $n -lt 12 ]; do
            if [ "$probe_ok" -eq 1 ] && [ -s "$cap" ]; then break; fi
            sleep 0.4
            n=$((n+1))
        done
        kill "$tp" 2>/dev/null
        wait "$tp" 2>/dev/null
        if [ "$probe_ok" -ne 1 ]; then
            rm -f "$cap"
            exit 1
        fi
        cat "$cap" 2>/dev/null
        rm -f "$cap"
        """
        let result = runner.run("/bin/sh", ["-c", script], timeout: 14)
        let captured = result.stdout.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.contains("UDP") }
        if result.ok, let captured {
            return (true, "UDP-Probe von außen empfangen: \(captured)")
        }
        if !result.ok && result.exitCode == 124 {
            return (false, "Probe abgelaufen")
        }
        return (false, "keine UDP-Probe auf Port \(port) empfangen")
    }
}
