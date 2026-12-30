// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RemoteAccess",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "RemoteAccessCore", targets: ["RemoteAccessCore"]),
        .executable(name: "RemoteAccess", targets: ["RemoteAccessApp"]),
        .executable(name: "remote-access", targets: ["RemoteAccessCLI"]),
        .executable(name: "remote-accessd", targets: ["RemoteAccessDaemon"]),
    ],
    targets: [
        .target(
            name: "RemoteAccessCore",
            path: "Sources/RemoteAccessCore"
        ),
        .executableTarget(
            name: "RemoteAccessCLI",
            dependencies: ["RemoteAccessCore"],
            path: "Sources/remote-access-cli"
        ),
        .executableTarget(
            name: "RemoteAccessDaemon",
            dependencies: ["RemoteAccessCore"],
            path: "Sources/remote-accessd"
        ),
        .executableTarget(
            name: "RemoteAccessApp",
            dependencies: ["RemoteAccessCore"],
            path: "Sources/RemoteAccessApp"
        ),
        .testTarget(
            name: "RemoteAccessCoreTests",
            dependencies: ["RemoteAccessCore"],
            path: "Tests/RemoteAccessCoreTests"
        ),
    ]
)
