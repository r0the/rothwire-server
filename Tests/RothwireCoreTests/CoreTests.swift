import XCTest
@testable import RothwireCore

final class CoreTests: XCTestCase {
    func testKeyDerivationMatchesWireGuardVector() {
        // `wg pubkey` for this private key.
        let privateKey = "yAnz5TF+lXXJte14tji3zlMNq+hd2rYUIgJBgB3fBmk="
        XCTAssertEqual(WireGuardKey.publicKey(fromPrivateKey: privateKey), "HIgo9xNzJMWLKASShiTqIybxZ0U3wGLiUeJ1PKf8ykw=")
    }

    func testGeneratedKeysAreClampedAndValid() {
        let key = WireGuardKey.generatePrivateKey()
        XCTAssertTrue(WireGuardKey.isValidPrivateKey(key))
        let data = Data(base64Encoded: key)!
        XCTAssertEqual(data[0] & 0x07, 0)
        XCTAssertEqual(data[31] & 0x80, 0)
        XCTAssertEqual(data[31] & 0x40, 0x40)
        XCTAssertNotNil(WireGuardKey.publicKey(fromPrivateKey: key))
        XCTAssertNotEqual(key, WireGuardKey.generatePrivateKey())
        XCTAssertFalse(WireGuardKey.isValidPrivateKey("not-a-key"))
    }

    func testCidrParsing() {
        let cidr = Cidr4("10.77.0.1/24")
        XCTAssertNotNil(cidr)
        XCTAssertEqual(cidr?.ip, "10.77.0.1")
        XCTAssertEqual(cidr?.netmask, "255.255.255.0")
        XCTAssertEqual(cidr?.networkAddress, "10.77.0.0")
        XCTAssertEqual(cidr?.subnet, "10.77.0.0/24")
        XCTAssertNil(Cidr4("10.77.0.1"))
        XCTAssertNil(Cidr4("10.77.0.1/33"))
        XCTAssertNil(Cidr4("10.77.0.256/24"))
        XCTAssertEqual(Cidr4("192.168.1.10/32")?.subnet, "192.168.1.10/32")
    }

    func testPeerAddressAllocation() throws {
        var state = makeTestState(users: ["alice"])
        XCTAssertEqual(state.peers.first?.address, "10.77.0.2")
        let second = try state.addPeer(name: "Laptop")
        XCTAssertEqual(second.address, "10.77.0.3")
        XCTAssertNotNil(second.presharedKey)
        XCTAssertThrowsError(try state.addPeer(name: "iPhone")) { error in
            XCTAssertEqual(error as? PeerError, .duplicateName("iPhone"))
        }
        XCTAssertThrowsError(try state.addPeer(name: "  "))
        state.removePeer(id: second.id)
        XCTAssertEqual(state.peers.count, 1)
        let third = try state.addPeer(name: "Laptop 2", presharedKey: false)
        XCTAssertEqual(third.address, "10.77.0.3")
        XCTAssertNil(third.presharedKey)
        XCTAssertEqual(WireGuardKey.publicKey(fromPrivateKey: third.privateKey), third.publicKey)
    }

    func testServerAndClientConfigRendering() {
        let state = makeTestState(users: ["alice"])
        let peer = state.peers[0]

        let serverConf = WireGuardConfig.renderServerConf(state)
        XCTAssertTrue(serverConf.contains("Address = 10.77.0.1/24"))
        XCTAssertTrue(serverConf.contains("ListenPort = 51820"))
        XCTAssertTrue(serverConf.contains("PublicKey = \(peer.publicKey)"))
        XCTAssertTrue(serverConf.contains("AllowedIPs = 10.77.0.2/32"))
        XCTAssertTrue(serverConf.contains("PresharedKey = \(peer.presharedKey ?? "")"))

        let setconf = WireGuardConfig.renderSetconf(state)
        XCTAssertFalse(setconf.contains("Address ="))
        XCTAssertTrue(setconf.contains("PrivateKey = \(state.wireguard.privateKey)"))

        let client = WireGuardConfig.renderClientConf(state, peer: peer)
        XCTAssertTrue(client.contains("PrivateKey = \(peer.privateKey)"))
        XCTAssertTrue(client.contains("Address = 10.77.0.2/32"))
        XCTAssertTrue(client.contains("Endpoint = vpn.example.com:51820"))
        XCTAssertTrue(client.contains("AllowedIPs = 10.77.0.0/24"))
        XCTAssertTrue(client.contains("PersistentKeepalive = 25"))
        XCTAssertFalse(client.contains("Address = 10.77.0.0/24"))
        let serverPub = WireGuardKey.publicKey(fromPrivateKey: state.wireguard.privateKey)
        XCTAssertTrue(client.contains("PublicKey = \(serverPub ?? "")"))

        // Default endpoint is the server's WireGuard IP when none is configured.
        var empty = state
        empty.wireguard.endpoint = ""
        let defaulted = WireGuardConfig.renderClientConf(empty, peer: peer)
        XCTAssertTrue(defaulted.contains("Endpoint = 10.77.0.1:51820"))
        XCTAssertTrue(defaulted.contains("WireGuard-IP 10.77.0.1"))
        XCTAssertEqual(WireGuardConfig.peerEndpointHost(for: empty.wireguard), "10.77.0.1")

        empty.wireguard.address = "10.88.0.1/24"
        let customAddress = WireGuardConfig.renderClientConf(empty, peer: peer)
        XCTAssertTrue(customAddress.contains("Endpoint = 10.88.0.1:51820"))
        XCTAssertEqual(WireGuardConfig.peerEndpointHost(for: empty.wireguard), "10.88.0.1")
    }

    func testEndpointResolutionAndClientRendering() {
        var state = makeTestState(users: ["alice"])
        let peer = state.peers[0]
        var settings = state.wireguard
        settings.endpoint = ""

        // Manual endpoint always wins.
        let manual = WireGuardConfig.resolveEndpoint(
            settings: state.wireguard, publicIP: "198.51.100.23", localIP: "192.168.50.10", publicReachable: true
        )
        XCTAssertEqual(manual.source, .manual)
        XCTAssertEqual(manual.host, "vpn.example.com")

        // Reachable public IP.
        let publicIP = WireGuardConfig.resolveEndpoint(
            settings: settings, publicIP: "198.51.100.23", localIP: "192.168.50.10", publicReachable: true
        )
        XCTAssertEqual(publicIP.host, "198.51.100.23")
        XCTAssertEqual(publicIP.source, .publicIP)
        XCTAssertEqual(publicIP.port, 51820)

        // Public IP not reachable or not yet checked: local IP.
        let blocked = WireGuardConfig.resolveEndpoint(
            settings: settings, publicIP: "198.51.100.23", localIP: "192.168.50.10", publicReachable: false
        )
        XCTAssertEqual(blocked.host, "192.168.50.10")
        XCTAssertEqual(blocked.source, .localIP)
        let unchecked = WireGuardConfig.resolveEndpoint(
            settings: settings, publicIP: "198.51.100.23", localIP: "192.168.50.10", publicReachable: nil
        )
        XCTAssertEqual(unchecked.source, .localIP)

        // Nothing known: WireGuard IP fallback.
        let fallback = WireGuardConfig.resolveEndpoint(
            settings: settings, publicIP: nil, localIP: nil, publicReachable: nil
        )
        XCTAssertEqual(fallback.host, "10.77.0.1")
        XCTAssertEqual(fallback.source, .wireguardIP)

        let info = EndpointInfo(publicIP: "198.51.100.23", localIP: "192.168.50.10", interface: "en0",
                                publicReachable: true, detail: nil, checkedAt: nil, port: 51820)
        XCTAssertEqual(WireGuardConfig.resolveEndpoint(settings: settings, info: info).source, .publicIP)
        let blockedInfo = EndpointInfo(publicIP: "198.51.100.23", localIP: "192.168.50.10", interface: "en0",
                                       publicReachable: false, detail: nil, checkedAt: nil, port: 51820)
        XCTAssertEqual(WireGuardConfig.resolveEndpoint(settings: settings, info: blockedInfo).source, .localIP)

        var automatic = state
        automatic.wireguard = settings
        let publicConf = WireGuardConfig.renderClientConf(automatic, peer: peer, endpoint: publicIP)
        XCTAssertTrue(publicConf.contains("Endpoint = 198.51.100.23:51820"))
        XCTAssertFalse(publicConf.contains("WireGuard-IP"))
        let localConf = WireGuardConfig.renderClientConf(automatic, peer: peer, endpoint: blocked)
        XCTAssertTrue(localConf.contains("Endpoint = 192.168.50.10:51820"))
        XCTAssertTrue(localConf.contains("lokale IP"))
    }

    func testReachabilityIsBoundToCheckedPort() {
        var state = makeTestState(users: ["alice"])
        state.wireguard.endpoint = ""
        let info = EndpointInfo(
            publicIP: "198.51.100.23",
            localIP: "192.168.50.10",
            publicReachable: true,
            port: 51821
        )
        let resolved = WireGuardConfig.resolveEndpoint(settings: state.wireguard, info: info)
        XCTAssertEqual(resolved.source, .localIP)
    }

    func testDumpParsing() {
        let dump = [
            "cHJpdmF0ZQ==\td2cHB1Yg==\t51820\toff",
            "cGVlcnB1Yg==\t(none)\t203.0.113.5:12345\t10.77.0.2/32\t1700000000\t1024\t2048\t25",
            "cGVlcjI=\t(none)\t(none)\t10.77.0.3/32\t0\t0\t0\toff",
        ].joined(separator: "\n")
        let runtime = WireGuardConfig.parseDump(dump)
        XCTAssertEqual(runtime?.listenPort, 51820)
        XCTAssertEqual(runtime?.publicKey, "d2cHB1Yg==")
        XCTAssertEqual(runtime?.peers.count, 2)
        XCTAssertEqual(runtime?.peers[0].endpoint, "203.0.113.5:12345")
        XCTAssertEqual(runtime?.peers[0].latestHandshake, Date(timeIntervalSince1970: 1700000000))
        XCTAssertEqual(runtime?.peers[0].rxBytes, 1024)
        XCTAssertEqual(runtime?.peers[0].txBytes, 2048)
        XCTAssertNil(runtime?.peers[1].latestHandshake)
        XCTAssertEqual(runtime?.peers[1].endpoint, "")
        XCTAssertNil(WireGuardConfig.parseDump(""))
    }

    func testStateRoundTripAndValidation() throws {
        let state = makeTestState(users: ["alice", "bob"])
        let data = try StateStore.encode(state)
        let decoded = try StateStore.decode(data)
        XCTAssertEqual(decoded, state)
        XCTAssertNoThrow(try state.validated())

        var badUser = state
        badUser.users = ["bad name"]
        XCTAssertThrowsError(try badUser.validated())
        var badPort = state
        badPort.wireguard.listenPort = 70000
        XCTAssertThrowsError(try badPort.validated())
        var badEndpoint = state
        badEndpoint.wireguard.endpoint = "http://example.com"
        XCTAssertThrowsError(try badEndpoint.validated())
        var badKey = state
        badKey.wireguard.privateKey = ""
        XCTAssertThrowsError(try badKey.validated())
        var badPeer = state
        badPeer.peers[0].address = "not-an-ip"
        XCTAssertThrowsError(try badPeer.validated())
    }

    func testUserSanitizing() {
        XCTAssertEqual(DesiredState.sanitizedUsers([" alice ", "bob", "alice", "bad name", "-x", "a_b-c.d"]), ["alice", "bob", "a_b-c.d"])
        XCTAssertEqual(DesiredState.slug(for: "Mein iPhone (Privat)!"), "mein-iphone-privat")
        XCTAssertEqual(DesiredState.slug(for: "!!!"), "peer")
    }

    func testEmptyUsersAreRejectedForRemoteAccess() {
        var state = makeTestState(users: [])
        XCTAssertThrowsError(try state.validated())
        state.features = FeatureFlags()
        XCTAssertNoThrow(try state.validated())
    }

    func testEmptySSHUsersDenyAll() {
        let dropIn = SystemToolkit.renderSSHDDropIn(users: [])
        XCTAssertTrue(dropIn.contains("DenyUsers *"))
        XCTAssertFalse(dropIn.contains("AllowUsers"))
    }

    func testPeerNameAndDNSValidation() {
        var badName = makeTestState(users: ["alice"])
        badName.peers[0].name = "bad\n[Interface]"
        XCTAssertThrowsError(try badName.validated())

        var badDNS = makeTestState(users: ["alice"])
        badDNS.wireguard.dns = "10.0.0.1\nDNS = injected"
        XCTAssertThrowsError(try badDNS.validated())
        badDNS.wireguard.dns = "10.0.0.1, 2001:db8::1"
        XCTAssertNoThrow(try badDNS.validated())
    }

    func testSmallPrefixesDoNotAllocatePeers() {
        var settings = WireGuardSettings(
            privateKey: WireGuardKey.generatePrivateKey(),
            address: "10.77.0.1/32"
        )
        XCTAssertNil(WireGuardConfig.nextAvailableAddress(settings: settings, peers: []))
        settings.address = "10.77.0.1/31"
        XCTAssertNil(WireGuardConfig.nextAvailableAddress(settings: settings, peers: []))
    }

    func testPeerAddressAndKeyValidation() {
        var outside = makeTestState(users: ["alice"])
        outside.peers[0].address = "10.88.0.2"
        XCTAssertThrowsError(try outside.validated())

        var serverAddress = makeTestState(users: ["alice"])
        serverAddress.peers[0].address = "10.77.0.1"
        XCTAssertThrowsError(try serverAddress.validated())

        var mismatch = makeTestState(users: ["alice"])
        mismatch.peers[0].publicKey = WireGuardKey.publicKey(
            fromPrivateKey: WireGuardKey.generatePrivateKey()
        )!
        XCTAssertThrowsError(try mismatch.validated())

        var duplicate = makeTestState(users: ["alice"])
        duplicate.peers.append(duplicate.peers[0])
        XCTAssertThrowsError(try duplicate.validated())
    }

    func testConfigRenderingSanitizesControlCharacters() {
        var badName = makeTestState(users: ["alice"])
        badName.peers[0].name = "bad\n[Interface]"
        let server = WireGuardConfig.renderServerConf(badName)
        XCTAssertFalse(server.contains("bad\n[Interface]"))

        var badDNS = makeTestState(users: ["alice"])
        badDNS.wireguard.dns = "10.0.0.1\nDNS = injected"
        let client = WireGuardConfig.renderClientConf(badDNS, peer: badDNS.peers[0])
        XCTAssertFalse(client.contains("DNS ="))
    }

    func testDefaultPathsUseRothwireServerDirectories() {
        let home = URL(fileURLWithPath: "/Users/alice", isDirectory: true)
        let paths = RothwirePaths.default(home: home)
        XCTAssertEqual(paths.stateFileURL.path, "/Library/Application Support/Rothwire Server/state/state.json")
        XCTAssertEqual(paths.statusFileURL.path, "/Library/Application Support/Rothwire Server/status.json")
        XCTAssertEqual(paths.userHomeDirectory.path, "/Users/alice")
    }

    func testOpenCodeDefaultsAndPaths() {
        XCTAssertEqual(OpenCode.defaultPort, 49374)
        XCTAssertEqual(OpenCode.defaultHost, "127.0.0.1")
        XCTAssertEqual(OpenCode.defaultURLString, "http://127.0.0.1:49374")
        let plistURL = OpenCode.launchAgentURL(home: URL(fileURLWithPath: "/Users/alice", isDirectory: true))
        XCTAssertEqual(plistURL.path, "/Users/alice/Library/LaunchAgents/ai.opencode.service.plist")
    }

    func testFeatureFlagsDecodeWithoutOpenCodeKey() throws {
        let json = #"{"ssh":true,"vnc":false,"wireguard":true}"#
        let flags = try JSONDecoder().decode(FeatureFlags.self, from: Data(json.utf8))
        XCTAssertTrue(flags.ssh)
        XCTAssertTrue(flags.wireguard)
        XCTAssertFalse(flags.opencode)
        XCTAssertTrue(flags.anyEnabled)
        var mutable = FeatureFlags()
        mutable[.opencode] = true
        XCTAssertTrue(mutable.opencode)
        XCTAssertTrue(mutable.anyEnabled)
    }

    func testPureServerModeRoundTripAndLegacyDefault() throws {
        var state = makeTestState(users: ["alice"])
        XCTAssertTrue(state.pureServerMode)
        state.pureServerMode = false
        let data = try StateStore.encode(state)
        XCTAssertFalse(try StateStore.decode(data).pureServerMode)

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "pureServerMode")
        let legacyData = try JSONSerialization.data(withJSONObject: json)
        let legacy = try StateStore.decode(legacyData)
        XCTAssertTrue(legacy.pureServerMode)
    }

    func testStateStoreWritesPrivateFile() throws {
        let paths = makeTempPaths()
        let store = StateStore(paths: paths)
        XCTAssertNil(try store.load())
        let state = makeTestState(users: ["alice"])
        try store.save(state)
        let loaded = try store.load()
        XCTAssertEqual(loaded, state)
        let attrs = try FileManager.default.attributesOfItem(atPath: paths.stateFileURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: paths.stateDirectory.path)
        XCTAssertEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }

    func testStateStoreLoadValidatesState() throws {
        let paths = makeTempPaths()
        var state = makeTestState(users: ["alice"])
        state.wireguard.listenPort = 70000
        try FileManager.default.createDirectory(at: paths.stateDirectory, withIntermediateDirectories: true)
        try StateStore.encode(state).write(to: paths.stateFileURL)
        XCTAssertThrowsError(try StateStore(paths: paths).load())
    }

    func testSecureFileWriterWritesPrivateFile() throws {
        let paths = makeTempPaths()
        try FileManager.default.createDirectory(at: paths.stateDirectory, withIntermediateDirectories: true)
        let url = paths.stateDirectory.appendingPathComponent("client.conf")
        try SecureFileWriter.write(data: Data("secret".utf8), to: url)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }
}
