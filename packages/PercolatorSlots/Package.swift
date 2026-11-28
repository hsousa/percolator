// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PercolatorSlots",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "Slots", targets: ["Slots"]),
        // The xcslot JSON API (ADR 0030): models + process runner, no deps. What percolatord links instead of `Slots`.
        .library(name: "SlotsClient", targets: ["SlotsClient"]),
        .executable(name: "xcslot", targets: ["xcslot"]),
    ],
    dependencies: [
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", exact: "0.63.2"),
    ],
    targets: [
        .target(name: "SlotsClient", plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]),
        .target(name: "Slots", dependencies: ["SlotsClient"], plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]),
        .executableTarget(name: "xcslot", dependencies: ["Slots", "SlotsClient"], plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]),
        .testTarget(name: "SlotsTests", dependencies: ["Slots", "SlotsClient", "xcslot"], plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]),
    ]
)
