// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PercolatorSlots",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "Slots", targets: ["Slots"]),
        .executable(name: "xcslot", targets: ["xcslot"]),
    ],
    dependencies: [
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", exact: "0.63.2"),
    ],
    targets: [
        .target(name: "Slots", plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]),
        .executableTarget(name: "xcslot", dependencies: ["Slots"], plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]),
        .testTarget(name: "SlotsTests", dependencies: ["Slots", "xcslot"], plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]),
    ]
)
