// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PercolatorUI",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        .library(name: "PercolatorUI", targets: ["PercolatorUI"]),
    ],
    dependencies: [
        .package(path: "../PercolatorProtocol"),
        .package(path: "../PercolatorClient"),
    ],
    targets: [
        .target(
            name: "PercolatorUI",
            dependencies: [
                .product(name: "PercolatorProtocol", package: "PercolatorProtocol"),
                .product(name: "PercolatorClient", package: "PercolatorClient"),
            ],
            resources: [.process("Resources")]
        ),
        .testTarget(name: "PercolatorUITests", dependencies: ["PercolatorUI"]),
    ]
)
