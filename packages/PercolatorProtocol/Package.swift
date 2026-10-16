// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PercolatorProtocol",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        .library(name: "PercolatorProtocol", targets: ["PercolatorProtocol"]),
    ],
    targets: [
        .target(name: "PercolatorProtocol"),
        .testTarget(name: "PercolatorProtocolTests", dependencies: ["PercolatorProtocol"]),
    ]
)
