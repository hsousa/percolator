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
        // The MCP server an agent runs to reach its session's browser tabs (#258). Ships next to percolatord.
        .executable(name: "percolator-mcp", targets: ["percolator-mcp"]),
        // Per-simulator worker the daemon supervises (#288). Ships next to percolatord.
        .executable(name: "percolator-sim-worker", targets: ["percolator-sim-worker"]),
        // The bundled panels' program (#1433, ADR 0050): `percolator-panels <panel>`. Ships next to percolatord.
        .executable(name: "percolator-panels", targets: ["percolator-panels"]),
        // What a browser starts for the issue extension (#1709, ADR 0076). Ships next to percolatord.
        .executable(name: "percolator-issue-link", targets: ["percolator-issue-link"]),
        // The iOS UI-test lane's fixture server on the Mac (#431). Test tooling: never shipped.
        .executable(name: "percolator-ui-harness", targets: ["percolator-ui-harness"]),
    ],
    dependencies: [
        .package(path: "../PercolatorProtocol"),
        .package(path: "../PercolatorClient"),
        .package(path: "../PercolatorSlots"),
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins", exact: "0.65.1"),
        // The daemon database (ADR 0026): only PercolatorStore imports it (LayeringGuardTests). Bump by hand, exact.
        .package(url: "https://github.com/groue/GRDB.swift", exact: "7.12.1"),
    ],
    targets: [
        // The daemon database (ADR 0026, #998). The only GRDB importer; its public API never shows GRDB types.
        .target(
            name: "PercolatorStore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            exclude: ["AGENTS.md", "CLAUDE.md"],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        // libghostty-vt (ADR 0049, #1384): a macOS arm64 static xcframework that scripts/ghostty-vt/build.sh builds from
        // the pin in scripts/ghostty-vt/pin and publishes as this repo's release asset. Bump: docs/internals/ghostty-vt.md.
        .binaryTarget(
            name: "GhosttyVt",
            url: "https://github.com/hsousa/percolator/releases/download/deps/ghostty-vt-1.1.0/GhosttyVt.xcframework.zip",
            checksum: "a7f7bbe858e643a0c97af9ebe5a49fdaeb4628169bfb4fcdfd044971d316de5b"
        ),
        // The daemon's terminal engine: the only GhosttyVt importer (LayeringGuardTests); never re-exports it.
        .target(
            name: "PercolatorVT",
            dependencies: ["GhosttyVt"],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        .target(
            name: "PercolatorCore",
            dependencies: [
                "PercolatorStore",
                "PercolatorVT",
                .product(name: "PercolatorProtocol", package: "PercolatorProtocol"),
                // The xcslot JSON API only (ADR 0030): never the `Slots` store (LayeringGuardTests).
                .product(name: "SlotsClient", package: "PercolatorSlots"),
            ],
            // Agent notes (AGENTS.md + its CLAUDE.md stub) next to the code they describe; not sources or resources.
            // Add a directory here when it gets its own AGENTS.md.
            exclude: [
                "Accounts/AGENTS.md", "Accounts/CLAUDE.md",
                "Agents/AGENTS.md", "Agents/CLAUDE.md",
                "Agents/Attachments/AGENTS.md", "Agents/Attachments/CLAUDE.md",
                "Config/AGENTS.md", "Config/CLAUDE.md",
                "Diff/AGENTS.md", "Diff/CLAUDE.md",
                "Disk/AGENTS.md", "Disk/CLAUDE.md",
                "Agents/Providers/Codex/AGENTS.md", "Agents/Providers/Codex/CLAUDE.md",
                "Browser/AGENTS.md", "Browser/CLAUDE.md",
                "Files/AGENTS.md", "Files/CLAUDE.md",
                "Git/AGENTS.md", "Git/CLAUDE.md",
                "Icons/AGENTS.md", "Icons/CLAUDE.md",
                "LinkPreviews/AGENTS.md", "LinkPreviews/CLAUDE.md",
                "MenuBar/AGENTS.md", "MenuBar/CLAUDE.md",
                "MergeQueue/AGENTS.md", "MergeQueue/CLAUDE.md",
                "Notifications/AGENTS.md", "Notifications/CLAUDE.md",
                "Panels/AGENTS.md", "Panels/CLAUDE.md",
                "Person/AGENTS.md", "Person/CLAUDE.md",
                "Ports/AGENTS.md", "Ports/CLAUDE.md",
                "Power/AGENTS.md", "Power/CLAUDE.md",
                "Remote/AGENTS.md", "Remote/CLAUDE.md",
                "Sessions/AGENTS.md", "Sessions/CLAUDE.md",
                "Simulators/AGENTS.md", "Simulators/CLAUDE.md",
                "Slots/AGENTS.md", "Slots/CLAUDE.md",
                "Terminals/AGENTS.md", "Terminals/CLAUDE.md",
            ],
            // GRDB loads into every module that loads PercolatorStore (a non-resilient package loads even `internal`
            // imports), and without SE-0444 its extension members (SQL `joined`, operators) join every file's lookup:
            // `[String]().joined(separator:)` picked GRDB's `SQL` overload in a test (#868).
            swiftSettings: [.enableUpcomingFeature("MemberImportVisibility")],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        // `xcslot` is built beside the daemon (`XcslotHelper`), never linked.
        .executableTarget(
            name: "percolatord", dependencies: ["PercolatorCore", .product(name: "xcslot", package: "PercolatorSlots")], swiftSettings: [.enableUpcomingFeature("MemberImportVisibility")],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]),
        .executableTarget(name: "percolator-pty-helper", plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]),
        // percolator-mcp's logic. A client of the daemon like the app: Protocol and Client only, never PercolatorCore.
        .target(
            name: "PercolatorMCPKit",
            dependencies: [
                .product(name: "PercolatorProtocol", package: "PercolatorProtocol"),
                .product(name: "PercolatorClient", package: "PercolatorClient"),
            ],
            exclude: ["AGENTS.md", "CLAUDE.md"],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        .executableTarget(
            name: "percolator-mcp",
            dependencies: ["PercolatorMCPKit"],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        // The issue extension's native messaging host: its logic is PercolatorClient's `IssueLinkHelper`.
        .executableTarget(
            name: "percolator-issue-link",
            dependencies: [.product(name: "PercolatorClient", package: "PercolatorClient")],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        // percolator-ui-harness's logic (#431; notes: apps/ios/AGENTS.md). A daemon client like percolator-mcp: Protocol
        // and Client only.
        .target(
            name: "PercolatorUIHarnessKit",
            dependencies: [
                .product(name: "PercolatorProtocol", package: "PercolatorProtocol"),
                .product(name: "PercolatorClient", package: "PercolatorClient"),
            ],
            // Run from the source tree (`FixtureDaemon.fakeClaude`), never bundled.
            exclude: ["fake-claude", "fake-codex", "AGENTS.md", "CLAUDE.md"],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        .executableTarget(
            name: "percolator-ui-harness",
            dependencies: ["PercolatorUIHarnessKit"],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        // percolator-panels' logic (#1433, ADR 0053): the JavaScript panel runner on JavaScriptCore. A panel program like
        // any other: reads stdin, prints a view tree, never reaches the daemon. Apple frameworks only.
        .target(
            name: "PercolatorPanelsKit",
            exclude: ["AGENTS.md", "CLAUDE.md"],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        .executableTarget(
            name: "percolator-panels",
            dependencies: ["PercolatorPanelsKit"],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        // percolator-sim-worker's logic (#288). Foundation only: never Protocol/Client/Core; Core never imports it.
        .target(
            name: "PercolatorSimWorkerKit",
            exclude: ["AGENTS.md", "CLAUDE.md"],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        .executableTarget(
            name: "percolator-sim-worker",
            dependencies: ["PercolatorSimWorkerKit"],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        .testTarget(
            name: "PercolatorSimWorkerKitTests",
            dependencies: ["PercolatorSimWorkerKit"],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        // Its own module: importing GRDB anywhere in a module puts its SQL operators on every file's expressions, and
        // PercolatorCoreTests' then time out type-checking (#998).
        .testTarget(
            name: "PercolatorStoreTests",
            dependencies: ["PercolatorStore", .product(name: "GRDB", package: "GRDB.swift")],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        // Its own module: links only the engine and its wrapper (fast to iterate on a pin bump).
        .testTarget(
            name: "PercolatorVTTests",
            dependencies: ["PercolatorVT"],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
        .testTarget(
            name: "PercolatorCoreTests",
            dependencies: [
                "PercolatorCore",
                "PercolatorStore",
                "PercolatorMCPKit",
                "PercolatorPanelsKit",
                "PercolatorSimWorkerKit",
                "PercolatorUIHarnessKit",
                .product(name: "PercolatorProtocol", package: "PercolatorProtocol"),
                .product(name: "PercolatorClient", package: "PercolatorClient"),
                .product(name: "SlotsClient", package: "PercolatorSlots"),
                .product(name: "xcslot", package: "PercolatorSlots"),
            ],
            // Read straight from the source tree via #filePath (see ClaudeFixtures), not bundled.
            exclude: ["Fixtures"],
            // GRDB loads into every module that loads PercolatorStore (a non-resilient package loads even `internal`
            // imports), and without SE-0444 its extension members (SQL `joined`, operators) join every file's lookup:
            // `[String]().joined(separator:)` picked GRDB's `SQL` overload in a test (#868).
            swiftSettings: [.enableUpcomingFeature("MemberImportVisibility")],
            plugins: [.plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")]
        ),
    ]
)
