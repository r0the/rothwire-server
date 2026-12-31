import XCTest
@testable import RothwireCore

final class WireGuardToolVersionsTests: XCTestCase {
    func testParsesBundledToolManifest() {
        let manifest = """
        Bundled WireGuard tools (built from upstream sources, no Homebrew at runtime):

        wireguard-go 0.0.20250522 (tag 0.0.20250522, commit f333402, MIT)
          source: https://github.com/WireGuard/wireguard-go
        wireguard-tools 1.0.20250521 (tag v1.0.20250521, commit e2ecaaa, GPL-2.0)
          source: https://github.com/WireGuard/wireguard-tools
          only the `wg` executable is bundled; `wg-quick` is not needed.
        """

        let versions = WireGuardToolVersions.parse(manifest)
        XCTAssertEqual(versions, [
            WireGuardToolVersion(name: "wireguard-go", version: "0.0.20250522"),
            WireGuardToolVersion(name: "wireguard-tools", version: "1.0.20250521"),
        ])
        XCTAssertEqual(versions[1].displayName, "wireguard-tools (wg)")
    }

    func testLoadReadsManifestFromToolsDirectory() {
        let paths = makeTempPaths()
        writeFile(paths.toolsDirectory.appendingPathComponent("VERSIONS"), """
        wireguard-go v1.2.3
        wireguard-tools 4.5.6
        not-a-tool 7.8.9
        """)

        let versions = WireGuardToolVersions.load(from: paths.toolsDirectory)
        XCTAssertEqual(versions.map(\.name), ["wireguard-go", "wireguard-tools"])
        XCTAssertEqual(versions.map(\.version), ["v1.2.3", "4.5.6"])
    }

    func testMissingManifestReturnsEmpty() {
        let paths = makeTempPaths()
        XCTAssertTrue(WireGuardToolVersions.load(from: paths.toolsDirectory).isEmpty)
    }
}
