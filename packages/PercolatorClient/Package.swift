// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PercolatorClient",
    platforms: [.macOS("27.0"), .iOS("26.0")],
    products: [
        .library(name: "PercolatorClient", targets: ["PercolatorClient"]),
        .library(name: "PercolatorDemo", targets: ["PercolatorDemo"]),
    ],
    dependencies: [
        .package(path: "../PercolatorProtocol"),
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", exact: "0.63.2"),
    ],
    targets: [
        .target(
            name: "PercolatorClient",
            dependencies: [.product(name: "PercolatorProtocol", package: "PercolatorProtocol")],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        .target(
            name: "PercolatorDemo",
            dependencies: ["PercolatorClient", .product(name: "PercolatorProtocol", package: "PercolatorProtocol")],
            // A byte copy of `fixtures/demo-world.json` (#1183): an app can't read the checkout; `DemoWorldTests` checks the copy.
            resources: [.copy("Resources/demo-world.json")],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        .testTarget(name: "PercolatorClientTests", dependencies: ["PercolatorClient", "PercolatorDemo", .product(name: "PercolatorProtocol", package: "PercolatorProtocol")], plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]),
    ]
)
