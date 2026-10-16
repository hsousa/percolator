// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PercolatorClient",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        .library(name: "PercolatorClient", targets: ["PercolatorClient"]),
    ],
    dependencies: [
        .package(path: "../PercolatorProtocol"),
    ],
    targets: [
        .target(
            name: "PercolatorClient",
            dependencies: [.product(name: "PercolatorProtocol", package: "PercolatorProtocol")]
        ),
        .testTarget(name: "PercolatorClientTests", dependencies: ["PercolatorClient", .product(name: "PercolatorProtocol", package: "PercolatorProtocol")]),
    ]
)
