import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A provider that only carries an id and a marker, to tell registry entries apart.
private struct MarkedProvider: AgentProvider {
    let id: ProviderID
    let marker: String
    private let claude = ClaudeProvider()

    func info(config: ResolvedConfig, environment: [String: String]) async -> ProviderInfo {
        ProviderInfo(id: id, displayName: marker, available: true)
    }
    func resolveBinary(config: ResolvedConfig, environment: [String: String]) -> URL? { nil }
    var missingBinaryMessage: String { marker }
    func launchEnvironment(base: [String: String], config: ResolvedConfig, accountOverlay: [String: String]) -> [String: String] { base }
    func launch( // swiftlint:disable:this function_parameter_count - the launch seam: one value per input (#258 added `mcp`)
        binary: URL, conversation: ConversationStart, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        workspace: URL, baseEnvironment: [String: String], accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> ProcessConfiguration {
        ProcessConfiguration(executable: binary, arguments: [], environment: [:], currentDirectory: workspace)
    }
    func makeConnection() -> any ProviderConnection { ClaudeConnection() }
    func isValidConversationID(_ id: String) -> Bool { false }
    var mintsConversationID: Bool { true }
    func terminalProgram(
        binary: URL, conversationID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String, workspace: URL,
        accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> TerminalProgram? { nil }
    func rebuildHistory(conversationID: String, context: HistoryContext, byteBudget: Int) async -> RebuiltHistory? { nil }
    func makeMirror(
        conversationID: String, context: HistoryContext, interval: Duration, publish: @escaping @Sendable (AgentEvent) -> Void
    ) async -> any HistoryMirror {
        await claude.makeMirror(conversationID: conversationID, context: context, interval: interval, publish: publish)
    }
    func conversationsCreated(since: Date, excluding: Set<String>, context: HistoryContext) async -> [String] { [] }
    func hasConversation(_ conversationID: String, context: HistoryContext, searchAllFolders: Bool) async -> Bool { false }
    func probeConfiguration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], home: URL
    ) -> ProcessConfiguration {
        ProcessConfiguration(executable: binary, arguments: [], environment: [:], currentDirectory: home)
    }
    func probe(_ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry) async -> CatalogProbeResult? { nil }
    func accountOverlay(for account: AccountID?, store: AccountStore) async throws -> [String: String] { [:] }
    func clearingInheritedAccount(_ environment: [String: String], accountsRoot: URL) -> [String: String] { environment }
    var strippedVariables: Set<String> { [] }
    var authStatusArguments: [String] { [] }
    func authStatus(_ data: Data) -> AccountAuthStatus { .unreadable }
    func identity(fromConfigDirectory directory: URL) -> AccountIdentity? { nil }
}

@Suite(.timeLimit(.minutes(1))) struct AgentProvidersTests {
    @Test func claudeIsTheClaudeRawValue() {
        #expect(ProviderID.claude.rawValue == "claude")
        #expect(ProviderID("claude") == .claude)
        #expect(ProviderID(rawValue: "codex") != .claude)
    }

    @Test func theDefaultRegistryHasClaudeAndCodex() throws {
        let provider = try #require(AgentProviders.default[.claude])
        #expect(provider.id == .claude)
        #expect(provider is ClaudeProvider)
        let codex = try #require(AgentProviders.default[.codex])
        #expect(codex.id == .codex)
        #expect(codex is CodexProvider)
        #expect(AgentProviders.default.ids == [.claude, .codex])
        // The account registry stays Claude's.
        #expect(AgentProviders.accountsProvider.id == .claude)
    }

    @Test func anUnknownIDIsNil() {
        #expect(AgentProviders.default["gemini"] == nil)
        #expect(AgentProviders.default[""] == nil)
        #expect(AgentProviders([])[.claude] == nil)
    }

    @Test func theFirstOfDuplicateIDsWins() throws {
        let registry = AgentProviders([
            MarkedProvider(id: "x", marker: "first"), MarkedProvider(id: "y", marker: "other"), MarkedProvider(id: "x", marker: "second"),
        ])
        #expect(try #require(registry["x"]).missingBinaryMessage == "first")
        #expect(try #require(registry["y"]).missingBinaryMessage == "other")
        #expect(registry.ids == ["x", "y"])
    }

    @Test func shellQuotingSingleQuotesEveryWord() {
        let expected = ["": "''", "plain": "'plain'", "a b": "'a b'", "'": #"''\'''"#, "$(rm -rf /)": "'$(rm -rf /)'", "--model=x": "'--model=x'"]
        for (word, quoted) in expected {
            #expect(ShellQuoting.quote(word) == quoted)
        }
        #expect(ShellQuoting.quote("it's") == #"'it'\''s'"#)
    }

    /// ADR 0004: a provider that says nothing about its tool calls touches no paths through them; the test alias
    /// answers as Claude.
    @Test func touchedPathsDefaultToNoneAndTheAliasAnswersAsClaude() throws {
        let read = ToolUse(id: "t", name: "Read", input: .object(["file_path": .string("/tmp/a")]))
        #expect(MarkedProvider(id: "x", marker: "m").touchedPaths(in: read).isEmpty)
        let temp = try TempDir()
        defer { temp.remove() }
        #expect(TestAliasProvider("alias", loginScratch: temp.url).touchedPaths(in: read) == ["/tmp/a"])
    }

    /// #749: a provider without per-folder history relocates nothing; the test alias relocates as Claude.
    @Test func relocatingDefaultsToNothingAndTheAliasRelocatesAsClaude() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let id = "00000000-0000-4000-8000-000000000001"
        let old = temp.url.appending(path: "old", directoryHint: .isDirectory)
        let new = temp.url.appending(path: "new", directoryHint: .isDirectory)
        let projects = temp.url.appending(path: "config/projects", directoryHint: .isDirectory)
        let source = projects.appending(path: ClaudeTranscripts.folderName(forWorkspace: old), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("line\n".utf8).write(to: source.appending(path: "\(id).jsonl"))
        let environment = ["CLAUDE_CONFIG_DIR": temp.url.appending(path: "config").path]
        let context = HistoryContext(workspace: new, environment: environment, config: ResolvedConfig(PercolatorConfig()), registry: ProcessGroupRegistry(), binary: nil)
        let target = projects.appending(path: ClaudeTranscripts.folderName(forWorkspace: new)).appending(path: "\(id).jsonl")

        await MarkedProvider(id: "x", marker: "m").relocateConversation(id, context: context)
        #expect(!FileManager.default.fileExists(atPath: target.path))
        await TestAliasProvider("alias", loginScratch: temp.url.appending(path: "scratch")).relocateConversation(id, context: context)
        #expect(FileManager.default.fileExists(atPath: target.path))
    }

    /// #835: titling a conversation is Claude's (the alias's too); other providers do nothing.
    @Test func titleConversationDefaultsToNothingAndTheAliasTitlesAsClaude() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let id = "00000000-0000-4000-8000-000000000001"
        let workspace = temp.url.appending(path: "w", directoryHint: .isDirectory)
        let folder = temp.url.appending(path: "config/projects", directoryHint: .isDirectory)
            .appending(path: ClaudeTranscripts.folderName(forWorkspace: workspace), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let transcript = folder.appending(path: "\(id).jsonl")
        try Data("line\n".utf8).write(to: transcript)
        let environment = ["CLAUDE_CONFIG_DIR": temp.url.appending(path: "config").path]
        let context = HistoryContext(workspace: workspace, environment: environment, config: ResolvedConfig(PercolatorConfig()), registry: ProcessGroupRegistry(), binary: nil)

        await MarkedProvider(id: "x", marker: "m").titleConversation(id, title: "T", context: context)
        #expect(ClaudeTranscriptTitle.latest(in: transcript) == nil)
        await TestAliasProvider("alias", loginScratch: temp.url.appending(path: "scratch")).titleConversation(id, title: "T", context: context)
        #expect(ClaudeTranscriptTitle.latest(in: transcript) == "T")
    }

    /// #648: a provider without a recent-first read has no older part to give; the test alias reads as Claude.
    @Test func olderHistoryDefaultsToNoneAndTheAliasReadsItAsClaude() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let id = "00000000-0000-4000-8000-000000000001"
        let workspace = temp.url.appending(path: "w", directoryHint: .isDirectory)
        let folder = temp.url.appending(path: "config/projects", directoryHint: .isDirectory)
            .appending(path: ClaudeTranscripts.folderName(forWorkspace: workspace), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try RecentFirstLoadTests.transcript(0 ..< 4).write(to: folder.appending(path: "\(id).jsonl"))
        let environment = ["CLAUDE_CONFIG_DIR": temp.url.appending(path: "config").path]
        let context = HistoryContext(workspace: workspace, environment: environment, config: ResolvedConfig(PercolatorConfig()), registry: ProcessGroupRegistry(), binary: nil)
        let older = OlderHistory(start: 0, end: UInt64(RecentFirstLoadTests.transcript(0 ..< 2).count))

        #expect(await MarkedProvider(id: "x", marker: "m").rebuildOlderHistory(conversationID: id, context: context, older: older) == nil)
        let alias = TestAliasProvider("alias", loginScratch: temp.url.appending(path: "scratch"))
        let recent = try #require(await alias.rebuildRecentHistory(
            conversationID: id, context: context, byteBudget: 1 << 20, recentBytes: RecentFirstLoadTests.transcript(2 ..< 4).count
        ))
        #expect(recent.older == older)
        let rebuilt = try #require(await alias.rebuildOlderHistory(conversationID: id, context: context, older: older))
        #expect(rebuilt == ClaudeTranscripts.history(from: RecentFirstLoadTests.transcript(0 ..< 2)))
    }
}
