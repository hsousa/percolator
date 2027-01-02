import Foundation
import PercolatorProtocol

/// Where and how a provider reads a conversation's history: the workspace it ran in, the agent environment (with the
/// session's account overlay), the project's config, the process registry and the provider's binary (nil when it doesn't
/// resolve) for a provider that reads its history through a short-lived process rather than a file.
struct HistoryContext: Sendable {
    var workspace: URL
    var environment: [String: String]
    var config: ResolvedConfig
    var registry: ProcessGroupRegistry
    var binary: URL?
}

/// One conversation a fork may copy from, in search order (#147); `turnOpen` when it is the agent's live conversation
/// and a turn is in flight (its last turn can't be forked).
struct ConversationForkSource: Hashable, Sendable {
    var conversationID: String
    var turnOpen: Bool
}

/// Where a fork's copy goes: the new conversation id, the new session's working directory and its branch (nil: none or
/// unknown).
struct ConversationForkDestination: Hashable, Sendable {
    var conversationID: String
    var workspace: URL
    var branch: String?
}

/// A written fork: its file (removed again if the fork fails later) and the source conversation it was cut from.
struct ConversationFork: Hashable, Sendable {
    var file: URL
    var sourceConversationID: String
}

/// What a running process can't know: turns added to its conversation by another program (the person resuming it in
/// their own terminal).
protocol OutsideTurnsWatch: Sendable {
    /// Whether another program replied in the conversation since the watch was made or last asked.
    mutating func sawOutsideTurns() -> Bool
}

/// Everything the daemon needs to run one kind of agent CLI, apart from talking to a running process
/// (`ProviderConnection`): finding and launching it, its history, the catalog probe and its
/// accounts. Stateless; one value per provider, looked up in `AgentProviders`.
protocol AgentProvider: Sendable {
    /// The registry key.
    var id: ProviderID { get }
    /// What clients are told about this provider (`Snapshot.providers`): available iff `resolveBinary` finds the CLI for
    /// `config` in `environment` (pass the agent's, as `resolveBinary` wants), else unavailable with `missingBinaryMessage`.
    func info(config: ResolvedConfig, environment: [String: String]) async -> ProviderInfo

    // MARK: Launch

    /// The CLI to run: the configured path when set (nil if it isn't executable), else the first on `environment`'s
    /// `PATH`. Pass the agent's environment (`launchEnvironment`), so a `PATH` from config is what is searched.
    func resolveBinary(config: ResolvedConfig, environment: [String: String]) -> URL?
    /// The `launchFailed` message when `resolveBinary` finds nothing.
    var missingBinaryMessage: String { get }
    /// The agent's environment: the provider's defaults, then `base` (the shell's) minus `strippedVariables`, then the
    /// account overlay, config `env` and `agent.env` on top.
    func launchEnvironment(base: [String: String], config: ResolvedConfig, accountOverlay: [String: String]) -> [String: String]
    /// The structured-mode launch of `binary` for one conversation: `.resume` continues it, `.new` starts one (under its
    /// id when given); an invalid id (`isValidConversationID`) never reaches argv: a fresh conversation starts.
    /// `baseEnvironment` is the shell's (layered as `launchEnvironment` does), `settings` nil resolves config's alone.
    /// `mcp`: the percolator MCP server this launch's agent gets (its tools and hint), told to the CLI the provider's way;
    /// nil: none (`percolator-mcp` not found), the launch is as before.
    func launch( // swiftlint:disable:this function_parameter_count - the launch seam: one value per input (#258 added `mcp`)
        binary: URL, conversation: ConversationStart, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        workspace: URL, baseEnvironment: [String: String], accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> ProcessConfiguration
    /// A codec for one running process.
    func makeConnection() -> any ProviderConnection
    /// Whether `id` may name a conversation (it goes into argv and file paths only if so).
    func isValidConversationID(_ id: String) -> Bool
    /// Whether the daemon names a new conversation (stored before the launch, `ConversationStart.new(id:)`); false: the
    /// provider names it and reports it (`.sessionIdentified`), and the agent has no conversation id until then.
    var mintsConversationID: Bool { get }
    /// What compacts a conversation as a turn, for the daemon's idle compaction (#449); nil: never compacted while idle.
    var idleCompactionPrompt: String? { get }
    /// `body` (`TurnContinuation.body`) as the prompt that continues a turn a daemon restart cut short (#494), worded so
    /// the provider's rebuilt history shows it as the continuation notice where it can.
    func continuationPrompt(_ body: String) -> String

    // MARK: History

    /// Whether `conversationID` has history a launch can continue. `searchAllFolders` false looks only where the
    /// context's workspace keeps its own (for an id that never ran).
    func hasConversation(_ conversationID: String, context: HistoryContext, searchAllFolders: Bool) async -> Bool
    /// Writes `destination`'s conversation: the first of `sources` holding reply `messageID`, cut after that reply's turn,
    /// read and written where `context` (the source session's) says. `forkPointNotFound` when none holds it or its turn is
    /// open; `providerUnavailable` (the default) when the provider can't fork. Only providers with `ProviderInfo.fork`.
    /// Returns what it wrote (`ConversationFork`), so a failed fork can remove it again and the kept turn results follow.
    func forkConversation(
        from sources: [ConversationForkSource], messageID: String, into destination: ConversationForkDestination, context: HistoryContext
    ) async throws -> ConversationFork
    /// Makes `conversationID` resumable from `context.workspace` after its session moved there (#749: unarchive into
    /// another pool slot). Copies, never moves or overwrites; nothing for a provider whose history isn't kept per
    /// folder (the default). Best effort.
    func relocateConversation(_ conversationID: String, context: HistoryContext) async
    /// Gives `conversationID` the session's name `title` where the provider's own resume list reads it (#835), when it
    /// doesn't say it already. Never creates a conversation; nothing for a provider without one (the default). Best effort.
    func titleConversation(_ conversationID: String, title: String, context: HistoryContext) async
    /// Watches `conversationID` for turns another program adds while the process about to be launched for it stays warm
    /// (#999). Made before the launch; `searchAllFolders` as for `hasConversation`. nil (the default) for a provider that
    /// locks a conversation to one writer.
    func outsideTurnsWatch(_ conversationID: String, context: HistoryContext, searchAllFolders: Bool) -> (any OutsideTurnsWatch)?

    /// The conversations in one of the provider's homes, the person's own included, with the folder each started in (#1728);
    /// none (the default) for a store that can't be read. A folder or file is opened only past `mayRead`: a link can lead into
    /// a folder macOS guards. Blocking: run on `BlockingIO`.
    func storedConversations(in home: URL, mayRead: (URL) -> Bool) -> [StoredConversation]

    // MARK: Catalog probe

    /// The token-free probe's launch of `binary`, in the agent environment with the account overlay, run in `home`.
    func probeConfiguration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], home: URL
    ) -> ProcessConfiguration
    /// Runs one probe; nil on any failure. The process is always gone when this returns.
    func probe(_ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry) async -> CatalogProbeResult?
    /// A project's token-free probe of its slash commands (#823): `binary` launched in `project` as its agents are; nil
    /// (the default) for a provider whose agents list none.
    func projectProbeConfiguration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], project: URL
    ) -> ProcessConfiguration?
    /// Runs a project's probe: the commands and their details only; nil on any failure (the default: never runs).
    func probeCommands(_ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry) async -> CatalogProbeResult?

    // MARK: Accounts

    /// The variables that run under `account`: `[:]` for nil or the default account; `accountUnavailable` for an
    /// account `store` no longer has.
    func accountOverlay(for account: AccountID?, store: AccountStore) async throws -> [String: String]
    /// `environment` without inherited account variables pointing under `accountsRoot` (a daemon started from an
    /// account's terminal).
    func clearingInheritedAccount(_ environment: [String: String], accountsRoot: URL) -> [String: String]
    /// Inherited variables every child of this provider drops (nesting markers).
    var strippedVariables: Set<String> { get }
    /// The arguments that print the account's sign-in status (read by `authStatus`).
    var authStatusArguments: [String] { get }
    /// Parses what `authStatusArguments` printed.
    func authStatus(_ data: Data) -> AccountAuthStatus
    /// The identity the CLI recorded in an account's config directory, nil when none.
    func identity(fromConfigDirectory directory: URL) -> AccountIdentity?
    /// Who `account` (nil: the System login, no overlay) is signed in as, asked of `binary` run in `environment` (the
    /// agent environment; the account's overlay goes on top) with `directory` as its cwd. nil (the default): the
    /// provider has no reader of its own, and `AccountService` reads the accounts provider's through
    /// `authStatusArguments`. An account `store` doesn't have, or another provider's, is `.unreadable`.
    func readIdentity(
        of account: AccountID?, store: AccountStore, binary: URL, environment: [String: String], directory: URL,
        registry: ProcessGroupRegistry
    ) async -> AccountAuthStatus?
    /// The browser sign-in for this provider's accounts (`AccountService` routes by `Account.provider`), running what
    /// `launch` resolves; nil (the default) when the provider has none or the daemon builds it itself (the
    /// accounts provider's).
    func makeAccountLogin(
        store: AccountStore, launch: @escaping AccountLoginLaunch, registry: ProcessGroupRegistry
    ) -> (any AccountLoginRunning)?
    /// Readies a turn's attachments (image conversion/encoding) before the runner writes the prompt. Called off the actors;
    /// its file reads and writes run through `BlockingIO` (#762), never on a cooperative-pool thread.
    func prepareAttachments(_ attachments: [ResolvedAttachment]) async -> [ResolvedAttachment]
    /// The paths (as the tool call wrote them) one of this provider's tool calls read or wrote, for the session's preview
    /// read scope (ADR 0004, `TouchedPaths`). The default: none.
    func touchedPaths(in use: ToolUse) -> [String]

    // MARK: Naming

    /// The provider's cheapest suitable model for naming (`"cheapest"`); nil when none can be told. `catalog` = the host's
    /// model catalog for this provider (may be empty).
    func namingModel(catalog: [ModelInfo]) -> String?
    /// Names one task: one prompt, no tools. nil on any failure/timeout/cancel; the process(es) are gone on return.
    func generateName(_ request: NameRequest, timeout: Duration, registry: ProcessGroupRegistry) async -> GeneratedName?
    /// Whether `request.task`, a turn's final message, reads as finished work (#1014, `TurnOutcomePrompt`): the naming
    /// one-shot's launch with the outcome prompt. nil on any failure, or for a provider without one (the default).
    func judgeFinished(_ request: NameRequest, timeout: Duration, registry: ProcessGroupRegistry) async -> Bool?

    // MARK: CLI defaults (#668)

    /// The CLI's own settings files in `environment` (the agent environment without an account overlay): an edit can
    /// change what it applies with no flag, so the daemon probes it again (the probe's `CatalogProbeResult.cliDefaults`).
    func cliDefaultsFiles(environment: [String: String]) -> [URL]
}

extension AgentProvider {
    /// None: the provider's agents list no slash commands.
    func projectProbeConfiguration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], project: URL
    ) -> ProcessConfiguration? { nil }

    /// Nil: nothing to probe.
    func probeCommands(_ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry) async -> CatalogProbeResult? {
        nil
    }

    /// What compacts this provider's conversation as a turn (Claude: `/compact`), sent as the daemon's idle compaction
    /// (#449, `IdleCompactor`); nil (the default): its agents are never compacted while idle.
    var idleCompactionPrompt: String? { nil }

    /// The prompt that compacts the conversation on an agent's request (#905, `agent.compact`): `idleCompactionPrompt`, with
    /// `focus` (what the summary keeps) after it as the compaction instruction; nil: the provider can't compact.
    func compactionPrompt(focus: String?) -> String? {
        guard let base = idleCompactionPrompt else { return nil }
        let trimmed = focus?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? base : "\(base) \(trimmed)"
    }

    /// Plain text (the default): a rebuilt history shows it as a prompt row.
    func continuationPrompt(_ body: String) -> String { body }

    func namingModel(catalog: [ModelInfo]) -> String? { nil }

    func generateName(_ request: NameRequest, timeout: Duration, registry: ProcessGroupRegistry) async -> GeneratedName? { nil }

    /// None: only a provider that compacts (Claude) has a use for it.
    func judgeFinished(_ request: NameRequest, timeout: Duration, registry: ProcessGroupRegistry) async -> Bool? { nil }

    /// None.
    func cliDefaultsFiles(environment: [String: String]) -> [URL] { [] }

    func prepareAttachments(_ attachments: [ResolvedAttachment]) async -> [ResolvedAttachment] { attachments }

    func touchedPaths(in use: ToolUse) -> [String] { [] }

    func makeAccountLogin(
        store: AccountStore, launch: @escaping AccountLoginLaunch, registry: ProcessGroupRegistry
    ) -> (any AccountLoginRunning)? { nil }

    func readIdentity(
        of account: AccountID?, store: AccountStore, binary: URL, environment: [String: String], directory: URL,
        registry: ProcessGroupRegistry
    ) async -> AccountAuthStatus? { nil }

    func forkConversation(
        from sources: [ConversationForkSource], messageID: String, into destination: ConversationForkDestination, context: HistoryContext
    ) async throws -> ConversationFork {
        throw ProtocolError(code: .providerUnavailable, message: "This agent can't fork a conversation")
    }

    func storedConversations(in home: URL, mayRead: (URL) -> Bool) -> [StoredConversation] { [] }

    func relocateConversation(_ conversationID: String, context: HistoryContext) async {}

    func titleConversation(_ conversationID: String, title: String, context: HistoryContext) async {}

    func outsideTurnsWatch(_ conversationID: String, context: HistoryContext, searchAllFolders: Bool) -> (any OutsideTurnsWatch)? { nil }
}
