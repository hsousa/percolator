// swift-tools-version: 6.2
import PackageDescription

// Guard for the checked-in app projects (ADR 0011): canonical form + allowed package references. The only user of
// apple/xcode-project-format; never a dependency of a product package.
let package = Package(
    name: "ProjectFormatCheck",
    platforms: [.macOS("27.0")],
    dependencies: [
        .package(url: "https://github.com/apple/xcode-project-format", exact: "0.1.0"),
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", exact: "0.63.2"),
    ],
    targets: [
        .target(
            name: "ProjectFormatCheck",
            dependencies: [.product(name: "XcodeProjectFormat", package: "xcode-project-format")],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        .testTarget(
            name: "ProjectFormatCheckTests",
            dependencies: ["ProjectFormatCheck"],
            resources: [.copy("Fixtures")],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
    ]
)
