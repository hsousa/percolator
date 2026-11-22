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
    /// The agent's attachment store directory (nil without a store): the only place a provider that names images by path
    /// may accept one from (`AttachmentResolution.pathPlaceholder`).
    var attachmentDirectory: URL?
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

/// A written fork: its file (removed again if the fork fails later), the source conversation it was cut from, and which of
/// the source's `TurnLog` results belong to the kept turns (joined by time, as `rebuild` does).
struct ConversationFork: Hashable, Sendable {
    enum KeptTurnResults: Hashable, Sendable {
        /// Cut at the end: every turn is kept.
        case all
        /// The results logged before the first dropped prompt's time.
        case before(Date)
        /// The dropped prompt has no time: which results are kept can't be told.
        case none
    }

    var file: URL
    var sourceConversationID: String
    var turnResults: KeptTurnResults
}

/// One unit of a conversation's history (a transcript line, say): the agent events it holds and when it was written (nil
/// when it doesn't say; the rebuild then counts it as the previous record's time).
struct HistoryRecord: Hashable, Sendable {
    var events: [AgentEvent]
    var timestamp: Date?
}

/// A conversation's history as its provider read it, oldest record first.
struct RebuiltHistory: Hashable, Sendable {
    var records: [HistoryRecord]
    /// The model, mode and effort the history shows, for a conversation whose records carry no session start.
    var info: AgentSessionInfo?
    /// The tokens the context held after the last top-level reply.
    var contextUsage: Int?
    /// Whether the records carry the turn results themselves; false: they come from the agent's `TurnLog`, merged by
    /// timestamp (Claude never writes its `result` line to the transcript).
    var hasTurnResults: Bool
    /// History before `records` that a recent-first read (`AgentProvider.rebuildRecentHistory`) left for
    /// `rebuildOlderHistory`; nil when the records start at the beginning (or the budget's edge).
    var older: OlderHistory?
}

/// Where the part of a history a recent-first read left out lies: a byte range of the provider's history file, meaningful
/// only to the provider that made it.
struct OlderHistory: Hashable, Sendable {
    var start: UInt64
    var end: UInt64
}

/// Follows a conversation's history while the agent's TUI runs in a terminal, publishing what it adds. `start()` follows
/// from what the history holds now (that part is in the conversation already); `stop()` makes one last read, so what was
/// written just before isn't lost, and nothing is published once it returns. A stopped mirror never starts again.
///
/// Lifecycle contract: `AgentProvider.makeMirror` acquires nothing (files, processes and subscriptions are taken in
/// `start()`), so the supervisor may drop a mirror that lost a race without ever starting or stopping it. `stop()` before
/// `start()` publishes nothing and releases whatever exists.
protocol HistoryMirror: Sendable {
    func start() async
    func stop() async
}

/// Everything the daemon needs to run one kind of agent CLI, apart from talking to a running process
/// (`ProviderConnection`): finding and launching it, its hand-off terminal, its history, the catalog probe and its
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

    // MARK: Hand-off

    /// The interactive CLI resuming `conversationID` in a terminal with the flags structured runs use; nil when the id
    /// is invalid or the provider has no terminal hand-off. `mcp` as for `launch`.
    func terminalProgram(
        binary: URL, conversationID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String, workspace: URL,
        accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> TerminalProgram?

    // MARK: History

    /// How many bytes of a conversation's history `rebuildHistory` is asked to read at most (`byteBudget`): what this
    /// provider's history can hold before older parts are left out.
    var historyByteBudget: Int { get }
    /// `conversationID`'s history, at most about `byteBudget` bytes of it from the end (older history is left out); nil
    /// when there is none (or the id is invalid). The supervisor passes `historyByteBudget`.
    func rebuildHistory(conversationID: String, context: HistoryContext, byteBudget: Int) async -> RebuiltHistory?
    /// Like `rebuildHistory`, but only about the last `recentBytes` of it when that starts at a turn (#648): what a first
    /// view shows, while `older` names the rest (within `byteBudget`) for `rebuildOlderHistory`. Default: the whole
    /// `rebuildHistory`.
    func rebuildRecentHistory(conversationID: String, context: HistoryContext, byteBudget: Int, recentBytes: Int) async -> RebuiltHistory?
    /// The part of the history `older` names, decoded on its own; nil when it can't be read as it was (gone, shortened).
    func rebuildOlderHistory(conversationID: String, context: HistoryContext, older: OlderHistory) async -> RebuiltHistory?
    /// A mirror of `conversationID`'s history for a hand-off, polling every `interval` and publishing each event it reads.
    /// Acquires nothing: it may be dropped unstarted (see `HistoryMirror`).
    func makeMirror(
        conversationID: String, context: HistoryContext, interval: Duration, publish: @escaping @Sendable (AgentEvent) -> Void
    ) async -> any HistoryMirror
    /// The ids of the conversations started in the context's workspace at or after `since` (a `/clear` or a fork inside
    /// the TUI), minus `excluding`.
    func conversationsCreated(since: Date, excluding: Set<String>, context: HistoryContext) async -> [String]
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
    /// Readies a turn's attachments (image conversion/encoding) before the runner writes the prompt. Called from a
    /// `@concurrent` step, never on an actor; must not block on anything but its own work.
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

    /// None (Codex: clients take its catalog's first model, the CLI's default).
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

    /// One conversation window, unless the provider keeps more history than a client is ever sent.
    var historyByteBudget: Int { ConversationWindow.byteBudget }

    func rebuildRecentHistory(conversationID: String, context: HistoryContext, byteBudget: Int, recentBytes: Int) async -> RebuiltHistory? {
        await rebuildHistory(conversationID: conversationID, context: context, byteBudget: byteBudget)
    }

    func rebuildOlderHistory(conversationID: String, context: HistoryContext, older: OlderHistory) async -> RebuiltHistory? { nil }

    func forkConversation(
        from sources: [ConversationForkSource], messageID: String, into destination: ConversationForkDestination, context: HistoryContext
    ) async throws -> ConversationFork {
        throw ProtocolError(code: .providerUnavailable, message: "This agent can't fork a conversation")
    }

    func relocateConversation(_ conversationID: String, context: HistoryContext) async {}

    func titleConversation(_ conversationID: String, title: String, context: HistoryContext) async {}
}
