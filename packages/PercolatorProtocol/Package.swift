// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PercolatorProtocol",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        .library(name: "PercolatorProtocol", targets: ["PercolatorProtocol"]),
    ],
    dependencies: [
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", exact: "0.63.2"),
    ],
    targets: [
        .target(name: "PercolatorProtocol", plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]),
        .testTarget(name: "PercolatorProtocolTests", dependencies: ["PercolatorProtocol"], plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]),
    ]
)
