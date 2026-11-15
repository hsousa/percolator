import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

/// Only a provider's folder knows its agent's format: no PercolatorCore source outside `Agents/Providers/Claude/` names
/// Claude's own types (comments included). The runner, supervisor, catalog prober, accounts and terminals go through
/// `AgentProvider` / `ProviderConnection`; `ClaudeProvider`, `ClaudeConnection` and `ModelInfo` (the wire's model
/// type) may be named elsewhere.
@Suite(.timeLimit(.minutes(1))) struct ProviderBoundaryTests {
    /// The types only `Agents/Providers/Claude/` may name.
    static let claudeOnly = [
        "ClaudeAdapter", "ClaudeLaunch", "ClaudeTranscripts", "LimitDetector", "ClaudeOutput", "AuthFailureDetector", "AccountIdentityReader",
        "CatalogProbe", "AccountEnvironment", "AccountLoginService", "LoginOutput", "ClaudeTranscriptDecoder", "TranscriptTail",
        "ClaudeMcpConfig",
    ]
    /// Names in `claudeOnly` no source defines any more, kept so they don't come back outside the folder.
    static let retired: Set<String> = ["ClaudeOutput"] // renamed `ProviderOutput` (#219)
    static let claudeFolder = "Agents/Providers/Claude/"
    /// Files outside the Claude folder that may still name one of `claudeOnly`, with the reason. 
    static let allowed: [String: String] = [
        "Daemon.swift": "builds Claude's sign-in runner (`AccountLoginService`); other providers' come from `AgentProvider.makeAccountLogin`",
        "Agents/Providers/Testing/TestAliasProvider.swift": "the DEBUG UI-test alias is Claude under another id: it lays its accounts out with Claude's variables (`AccountEnvironment`) and signs them in with Claude's runner (`AccountLoginService`)",
    ]

    static let sourcesRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Providers
        .deletingLastPathComponent() // PercolatorCoreTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // PercolatorCore
        .appending(path: "Sources/PercolatorCore", directoryHint: .isDirectory)

    /// The names of `claudeOnly` that `text` mentions as whole words.
    static func mentions(in text: String) -> [String] { mentions(in: words(in: text), of: claudeOnly) }

    /// The names of `names` among `words`, in `names` order.
    static func mentions(in words: Set<String>, of names: [String]) -> [String] { names.filter(words.contains) }

    /// The identifier words of `text` (runs of ASCII letters, digits, `_` and any non-ASCII byte): a name is in it iff
    /// `\bname\b` matches. One pass per file instead of a regex per name per file (#673).
    static func words(in text: String) -> Set<String> {
        let tokens = text.utf8.split { byte in
            byte < 0x80 && !(byte == UInt8(ascii: "_") || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte))
        }
        return Set(tokens.map { String(decoding: $0, as: UTF8.self) })
    }

    /// Path → names: each file outside `folder` (and not `allowed`) that names one of `names`.
    static func violations(in files: [String: Set<String>], outside folder: String, of names: [String],
                           allowed: [String: String]) -> [String: [String]] {
        var found: [String: [String]] = [:]
        for (path, words) in files where !path.hasPrefix(folder) && allowed[path] == nil {
            let named = mentions(in: words, of: names)
            if !named.isEmpty { found[path] = named }
        }
        return found
    }

    /// The name of the thread that reads the module, and each read's thread name (one per process, #673).
    static let readerName = "ProviderBoundaryTests.sources"
    static let reads = Mutex<[String]>([])

    /// Every Swift source under `sourcesRoot` (path relative to it → its words), read once per process on a thread of
    /// its own: the blocking reads never hold a cooperative-pool thread, and a saturated pool can't starve them (#673).
    static let loaded = Task<[String: Set<String>], any Error> {
        try await withCheckedThrowingContinuation { continuation in
            let thread = Thread { continuation.resume(with: Result { try readSources() }) }
            thread.name = readerName
            thread.start()
        }
    }

    /// `loaded`'s files; throws `CancellationError` once the test is cancelled (its time limit) before they're read.
    static func sources() async throws -> [String: Set<String>] {
        guard let result = await untilCancelled({ await loaded.result }) else { throw CancellationError() }
        return try result.get()
    }

    private static func readSources() throws -> [String: Set<String>] {
        reads.withLock { $0.append(Thread.current.name ?? "") }
        let root = sourcesRoot.standardizedFileURL.path + "/"
        guard let walker = FileManager.default.enumerator(at: sourcesRoot, includingPropertiesForKeys: nil) else { return [:] }
        var files: [String: Set<String>] = [:]
        for case let url as URL in walker where url.pathExtension == "swift" {
            let path = url.standardizedFileURL.path
            files[String(path.dropFirst(root.count))] = words(in: try String(contentsOf: url, encoding: .utf8))
        }
        return files
    }

    @Test func theModuleIsReadOnceOffThePool() async throws {
        _ = try await Self.sources()
        _ = try await Self.sources()
        #expect(Self.reads.withLock { $0 } == [Self.readerName])
    }

    @Test func aPlantedNameOutsideTheFolderIsAViolation() {
        let files: [String: Set<String>] = [
            "Agents/AgentRunner.swift": Self.words(in: "let adapter = ClaudeAdapter() // CodexWire"),
            Self.claudeFolder + "ClaudeAdapter.swift": Self.words(in: "struct ClaudeAdapter {}"),
            Self.codexFolder + "CodexWire.swift": Self.words(in: "enum CodexWire {}"),
            "Daemon.swift": Self.words(in: "AccountLoginService()"),
            "Agents/Providers/AgentProviders.swift": Self.words(in: "CodexProvider()"),
            "Agents/Clean.swift": Self.words(in: "ClaudeProvider(), MyClaudeAdapter"),
        ]
        #expect(Self.violations(in: files, outside: Self.claudeFolder, of: Self.claudeOnly, allowed: Self.allowed) ==
            ["Agents/AgentRunner.swift": ["ClaudeAdapter"]])
        #expect(Self.violations(in: files, outside: Self.codexFolder, of: Self.codexOnly, allowed: Self.codexAllowed) ==
            ["Agents/AgentRunner.swift": ["CodexWire"]])
    }

    @Test func noSourceOutsideTheClaudeFolderNamesClaudesTypes() async throws {
        let files = try await Self.sources()
        let outside = files.filter { !$0.key.hasPrefix(Self.claudeFolder) }
        let inside = files.filter { $0.key.hasPrefix(Self.claudeFolder) }
        // A wrong root would find nothing and pass: the scan must see the whole module.
        #expect(outside.count >= 80, "found \(outside.count) sources outside \(Self.claudeFolder) under \(Self.sourcesRoot.path)")
        for known in ["Daemon.swift", "Agents/AgentRunner.swift", "Agents/AgentSupervisor.swift", "Agents/CatalogProber.swift",
                      "Agents/AgentSupervisor+Rebuild.swift", "Accounts/AccountService.swift", "Terminals/TerminalSupervisor.swift",
                      "Agents/Providers/AgentProvider.swift"] {
            #expect(outside[known] != nil, "\(known) wasn't scanned")
        }
        #expect(inside[Self.claudeFolder + "ClaudeProvider.swift"] != nil)
        #expect(inside[Self.claudeFolder + "TranscriptTail.swift"] != nil)

        let found = Self.violations(in: files, outside: Self.claudeFolder, of: Self.claudeOnly, allowed: Self.allowed)
        for (path, named) in found.sorted(by: { $0.key < $1.key }) {
            Issue.record("\(path) names \(named.joined(separator: ", ")); only \(Self.claudeFolder) may")
        }
        #expect(Self.allowed.keys.allSatisfy { outside[$0] != nil }, "an allowed file no longer exists")
    }

    /// The symmetric scan: Codex's own types stay in `Agents/Providers/Codex/` (ProviderID/registry/config names are fine).
    static let codexOnly = [
        "CodexProvider", "CodexConnection", "CodexVersion", "CodexNoMirror", "CodexWire", "CodexItemMapper", "CodexPermissions",
        "CodexSettings", "CodexConnectionState", "CodexAppServer", "CodexHistory", "CodexHistoryMirror", "CodexMcpOverrides", "CodexToml",
    ]
    static let codexFolder = "Agents/Providers/Codex/"
    /// Files outside the Codex folder that may name one of `codexOnly`, with the reason.
    static let codexAllowed: [String: String] = [
        "Agents/Providers/AgentProviders.swift": "the registry lists the providers",
    ]

    static func codexMentions(in text: String) -> [String] { mentions(in: words(in: text), of: codexOnly) }

    @Test func noSourceOutsideTheCodexFolderNamesCodexsTypes() async throws {
        let files = try await Self.sources()
        let outside = files.filter { !$0.key.hasPrefix(Self.codexFolder) }
        let inside = files.filter { $0.key.hasPrefix(Self.codexFolder) }
        #expect(outside.count >= 80)
        #expect(inside[Self.codexFolder + "CodexProvider.swift"] != nil)
        let found = Self.violations(in: files, outside: Self.codexFolder, of: Self.codexOnly, allowed: Self.codexAllowed)
        for (path, named) in found.sorted(by: { $0.key < $1.key }) {
            Issue.record("\(path) names \(named.joined(separator: ", ")); only \(Self.codexFolder) may")
        }
        #expect(Self.codexAllowed.keys.allSatisfy { outside[$0] != nil }, "an allowed file no longer exists")
        // And the Claude folder never names Codex's types.
        for (path, words) in files where path.hasPrefix(Self.claudeFolder) {
            #expect(Self.mentions(in: words, of: Self.codexOnly).isEmpty, "\(path) names a Codex type")
        }
    }

    @Test func theCodexMatcherFindsWholeWords() {
        #expect(Self.codexMentions(in: "CodexProvider()") == ["CodexProvider"])
        #expect(Self.codexMentions(in: "MyCodexProvider, CodexProviders, ProviderID.codex").isEmpty)
    }

    /// The list stays current: each name is one the Claude folder uses, or retired (a renamed type leaves a dead entry).
    @Test func everyClaudeOnlyNameIsStillTheClaudeFolders() async throws {
        let inside = try await Self.sources().filter { $0.key.hasPrefix(Self.claudeFolder) }
        let used = Set(inside.values.flatMap { Self.mentions(in: $0, of: Self.claudeOnly) })
        #expect(used == Set(Self.claudeOnly).subtracting(Self.retired))
    }

    @Test func theMatcherFindsWholeWordsInCodeAndComments() {
        #expect(Self.mentions(in: "let adapter = ClaudeAdapter()") == ["ClaudeAdapter"])
        #expect(Self.mentions(in: "/// Same as `ClaudeLaunch.configuration`.") == ["ClaudeLaunch"])
        #expect(Self.mentions(in: "// LimitDetector and AccountIdentityReader") == ["LimitDetector", "AccountIdentityReader"])
        #expect(Self.mentions(in: "x: ClaudeOutput, y: AuthFailureDetector.self, ClaudeTranscripts.folderName") ==
            ["ClaudeTranscripts", "ClaudeOutput", "AuthFailureDetector"])
        #expect(Self.mentions(in: "ClaudeProvider(), ClaudeConnection(), ModelInfo, ClaudeAdapters, MyClaudeLaunch").isEmpty)
        // `_`, digits and non-ASCII letters are word characters, as for `\b`; other punctuation isn't.
        #expect(Self.mentions(in: "ClaudeAdapter_x, _ClaudeLaunch, LimitDetector2, éCatalogProbe, TranscriptTailé").isEmpty)
        #expect(Self.mentions(in: "(ClaudeAdapter)<ClaudeLaunch>[LimitDetector]{CatalogProbe}\"TranscriptTail\"") ==
            ["ClaudeAdapter", "ClaudeLaunch", "LimitDetector", "CatalogProbe", "TranscriptTail"])
    }
}
