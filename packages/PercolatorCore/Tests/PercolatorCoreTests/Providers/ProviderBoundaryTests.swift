import Foundation
import Testing
@testable import PercolatorCore

/// Only a provider's folder knows its agent's format: no PercolatorCore source outside `Agents/Providers/Claude/` names
/// Claude's own types (comments included). The runner, supervisor, catalog prober, accounts and terminals go through
/// `AgentProvider` / `ProviderConnection`; `ClaudeProvider`, `ClaudeConnection` and `ClaudeModel` (the wire's model
/// type) may be named elsewhere.
@Suite struct ProviderBoundaryTests {
    /// The types only `Agents/Providers/Claude/` may name.
    static let claudeOnly = [
        "ClaudeAdapter", "ClaudeLaunch", "ClaudeTranscripts", "LimitDetector", "ClaudeOutput", "AuthFailureDetector", "AccountIdentityReader",
        "CatalogProbe", "AccountEnvironment", "AccountLoginService", "LoginOutput"
    ]
    /// Names in `claudeOnly` no source defines any more, kept so they don't come back outside the folder.
    static let retired: Set<String> = ["ClaudeOutput"] // renamed `ProviderOutput` (#219)
    static let claudeFolder = "Agents/Providers/Claude/"
    /// Files outside the Claude folder that may still name one of `claudeOnly`, with the reason. 
    static let allowed: [String: String] = [
        "Daemon.swift": "Claude sign-in; per-provider in #225",
        "Accounts/AccountService.swift": "Claude sign-in; per-provider in #225",
    ]

    static let sourcesRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Providers
        .deletingLastPathComponent() // PercolatorCoreTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // PercolatorCore
        .appending(path: "Sources/PercolatorCore", directoryHint: .isDirectory)

    /// The names of `claudeOnly` that `text` mentions as whole words.
    static func mentions(in text: String) -> [String] {
        claudeOnly.filter { name in
            text.range(of: #"\b\#(name)\b"#, options: .regularExpression) != nil
        }
    }

    /// Every Swift source under `sourcesRoot`, by its path relative to it.
    static func sources() throws -> [String: String] {
        let root = sourcesRoot.standardizedFileURL.path + "/"
        guard let walker = FileManager.default.enumerator(at: sourcesRoot, includingPropertiesForKeys: nil) else { return [:] }
        var files: [String: String] = [:]
        for case let url as URL in walker where url.pathExtension == "swift" {
            let path = url.standardizedFileURL.path
            files[String(path.dropFirst(root.count))] = try String(contentsOf: url, encoding: .utf8)
        }
        return files
    }

    @Test func noSourceOutsideTheClaudeFolderNamesClaudesTypes() throws {
        let files = try Self.sources()
        let outside = files.filter { !$0.key.hasPrefix(Self.claudeFolder) }
        let inside = files.filter { $0.key.hasPrefix(Self.claudeFolder) }
        // A wrong root would find nothing and pass: the scan must see the whole module.
        #expect(outside.count >= 80, "found \(outside.count) sources outside \(Self.claudeFolder) under \(Self.sourcesRoot.path)")
        for known in ["Daemon.swift", "Agents/AgentRunner.swift", "Agents/AgentSupervisor.swift", "Agents/CatalogProber.swift",
                      "Agents/TranscriptTail.swift", "Accounts/AccountService.swift", "Terminals/TerminalSupervisor.swift",
                      "Agents/Providers/AgentProvider.swift"] {
            #expect(outside[known] != nil, "\(known) wasn't scanned")
        }
        #expect(inside[Self.claudeFolder + "ClaudeProvider.swift"] != nil)

        for (path, text) in outside.sorted(by: { $0.key < $1.key }) where Self.allowed[path] == nil {
            let named = Self.mentions(in: text)
            #expect(named.isEmpty, "\(path) names \(named.joined(separator: ", ")); only \(Self.claudeFolder) may")
        }
        #expect(Self.allowed.keys.allSatisfy { outside[$0] != nil }, "an allowed file no longer exists")
    }

    /// The list stays current: each name is one the Claude folder uses, or retired (a renamed type leaves a dead entry).
    @Test func everyClaudeOnlyNameIsStillTheClaudeFolders() throws {
        let inside = try Self.sources().filter { $0.key.hasPrefix(Self.claudeFolder) }
        let used = Set(inside.values.flatMap { Self.mentions(in: $0) })
        #expect(used == Set(Self.claudeOnly).subtracting(Self.retired))
    }

    @Test func theMatcherFindsWholeWordsInCodeAndComments() {
        #expect(Self.mentions(in: "let adapter = ClaudeAdapter()") == ["ClaudeAdapter"])
        #expect(Self.mentions(in: "/// Same as `ClaudeLaunch.configuration`.") == ["ClaudeLaunch"])
        #expect(Self.mentions(in: "// LimitDetector and AccountIdentityReader") == ["LimitDetector", "AccountIdentityReader"])
        #expect(Self.mentions(in: "x: ClaudeOutput, y: AuthFailureDetector.self, ClaudeTranscripts.folderName") ==
            ["ClaudeTranscripts", "ClaudeOutput", "AuthFailureDetector"])
        #expect(Self.mentions(in: "ClaudeProvider(), ClaudeConnection(), ClaudeModel, ClaudeAdapters, MyClaudeLaunch").isEmpty)
    }
}
