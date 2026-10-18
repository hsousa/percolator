// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PercolatorCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "PercolatorCore", targets: ["PercolatorCore"]),
        .executable(name: "percolatord", targets: ["percolatord"]),
        // Gives each terminal a controlling terminal, then execs its program (see PTYProcess). Ships next to percolatord.
        .executable(name: "percolator-pty-helper", targets: ["percolator-pty-helper"]),
    ],
    dependencies: [
        .package(path: "../PercolatorProtocol"),
        .package(path: "../PercolatorClient"),
    ],
    targets: [
        .target(
            name: "PercolatorCore",
            dependencies: [.product(name: "PercolatorProtocol", package: "PercolatorProtocol")]
        ),
        .executableTarget(name: "percolatord", dependencies: ["PercolatorCore"]),
        .executableTarget(name: "percolator-pty-helper"),
        .testTarget(
            name: "PercolatorCoreTests",
            dependencies: [
                "PercolatorCore",
                .product(name: "PercolatorProtocol", package: "PercolatorProtocol"),
                .product(name: "PercolatorClient", package: "PercolatorClient"),
            ],
            // Read straight from the source tree via #filePath (see ClaudeFixtures), not bundled.
            exclude: ["Fixtures"]
        ),
    ]
)
