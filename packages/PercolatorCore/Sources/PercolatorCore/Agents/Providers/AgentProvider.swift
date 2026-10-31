import Foundation
import PercolatorProtocol

/// Which agent CLI runs an agent (`"claude"`, later `"codex"`). Core-internal for now; the wire gets its own in #220.
struct ProviderID: Hashable, Sendable, RawRepresentable, ExpressibleByStringLiteral, CustomStringConvertible {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    init(stringLiteral value: String) {
        rawValue = value
    }

    var description: String { rawValue }

    /// Claude Code.
    static let claude: ProviderID = "claude"
}

/// Reads a provider's on-disk transcript one line at a time, keeping whatever state the format needs across lines.
/// One decoder per pass over a transcript (`AgentProvider.makeTranscriptDecoder`); start a new one for a new file.
protocol TranscriptDecoder: Sendable {
    /// The agent events `line` holds and its timestamp (nil when the line has none).
    mutating func decode(line: Data) -> (events: [AgentEvent], timestamp: Date?)
    /// The model, mode and effort the lines so far show (a transcript has no session start of its own).
    var sessionInfo: AgentSessionInfo? { get }
    /// The tokens the context held after the last top-level reply seen so far.
    var contextUsage: Int? { get }
}

/// Everything the daemon needs to run one kind of agent CLI, apart from talking to a running process
/// (`ProviderConnection`): finding and launching it, its hand-off terminal, its transcripts, the catalog probe and its
/// accounts. Stateless; one value per provider, looked up in `AgentProviders`.
protocol AgentProvider: Sendable {
    /// The registry key.
    var id: ProviderID { get }

    // MARK: Launch

    /// The CLI to run: the configured path when set (nil if it isn't executable), else the first on `environment`'s
    /// `PATH`. Pass the agent's environment (`launchEnvironment`), so a `PATH` from config is what is searched.
    func resolveBinary(config: ResolvedConfig, environment: [String: String]) -> URL?
    /// The `launchFailed` message when `resolveBinary` finds nothing.
    var missingBinaryMessage: String { get }
    /// The agent's environment: the provider's defaults, then `base` (the shell's) minus `strippedVariables`, then the
    /// account overlay, config `env` and `agent.env` on top.
    func launchEnvironment(base: [String: String], config: ResolvedConfig, accountOverlay: [String: String]) -> [String: String]
    // A launch needs every one of these: the binary, the conversation, config, settings, where it runs and its environment.
    // swiftlint:disable function_parameter_count
    /// The structured-mode launch of `binary` for one conversation. `resume` continues `conversationID`, else it is
    /// started under that id; an invalid id (`isValidConversationID`) never reaches argv: a fresh conversation starts.
    /// `baseEnvironment` is the shell's (layered as `launchEnvironment` does), `settings` nil resolves config's alone.
    func launch(
        binary: URL, conversationID: String, resume: Bool, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        workspace: URL, baseEnvironment: [String: String], accountOverlay: [String: String]
    ) -> ProcessConfiguration
    // swiftlint:enable function_parameter_count
    /// A codec for one running process.
    func makeConnection() -> any ProviderConnection
    /// Whether `id` may name a conversation (it goes into argv and file paths only if so).
    func isValidConversationID(_ id: String) -> Bool

    // MARK: Hand-off

    /// The interactive CLI resuming `conversationID` in a terminal with the flags structured runs use; nil when the id
    /// is invalid or the provider has no terminal hand-off.
    func terminalProgram(
        binary: URL, conversationID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        accountOverlay: [String: String]
    ) -> TerminalProgram?

    // MARK: Transcripts

    /// The transcript of `conversationID` for a conversation run in `workspace`, nil when there is none (or the id is
    /// invalid). `searchAllFolders` false looks only where `workspace`'s own transcripts go (for an id that never ran).
    func locateTranscript(conversationID: String, workspace: URL, environment: [String: String], searchAllFolders: Bool) -> URL?
    /// The ids of `workspace`'s transcripts created at or after `since`, minus `excluding`.
    func createdTranscripts(in workspace: URL, environment: [String: String], since: Date, excluding: Set<String>) -> [String]
    /// A fresh decoder for one transcript.
    func makeTranscriptDecoder() -> any TranscriptDecoder

    // MARK: Catalog probe

    /// The token-free probe's launch of `binary`, in the agent environment with the account overlay, run in `home`.
    func probeConfiguration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], home: URL
    ) -> ProcessConfiguration
    /// Runs one probe; nil on any failure. The process is always gone when this returns.
    func probe(_ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry) async -> CatalogProbeResult?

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
}

extension AgentProvider {
    /// `locateTranscript` searching every folder.
    func locateTranscript(conversationID: String, workspace: URL, environment: [String: String]) -> URL? {
        locateTranscript(conversationID: conversationID, workspace: workspace, environment: environment, searchAllFolders: true)
    }
}
