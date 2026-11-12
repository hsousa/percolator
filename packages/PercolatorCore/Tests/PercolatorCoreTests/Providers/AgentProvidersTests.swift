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
}
