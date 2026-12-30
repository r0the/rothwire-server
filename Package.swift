// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Rothwire",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "RothwireCore", targets: ["RothwireCore"]),
        .executable(name: "RothwireServer", targets: ["RothwireServerApp"]),
        .executable(name: "rothwire-server", targets: ["RothwireServerCLI"]),
        .executable(name: "rothwire-serverd", targets: ["RothwireServerDaemon"]),
    ],
    targets: [
        .target(
            name: "RothwireProcess",
            path: "Sources/RothwireProcess"
        ),
        .target(
            name: "RothwireCore",
            dependencies: ["RothwireProcess"],
            path: "Sources/RothwireCore"
        ),
        .executableTarget(
            name: "RothwireServerCLI",
            dependencies: ["RothwireCore"],
            path: "Sources/rothwire-server-cli"
        ),
        .executableTarget(
            name: "RothwireServerDaemon",
            dependencies: ["RothwireCore"],
            path: "Sources/rothwire-serverd"
        ),
        .executableTarget(
            name: "RothwireServerApp",
            dependencies: ["RothwireCore"],
            path: "Sources/RothwireServerApp"
        ),
        .testTarget(
            name: "RothwireCoreTests",
            dependencies: ["RothwireCore"],
            path: "Tests/RothwireCoreTests"
        ),
    ]
)
