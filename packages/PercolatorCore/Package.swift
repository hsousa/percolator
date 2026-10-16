// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PercolatorCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "PercolatorCore", targets: ["PercolatorCore"]),
        .executable(name: "percolatord", targets: ["percolatord"]),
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
