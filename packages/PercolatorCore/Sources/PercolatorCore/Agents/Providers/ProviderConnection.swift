import Foundation
import PercolatorProtocol

/// What one unit of provider output means to the daemon.
enum ProviderOutput: Equatable, Sendable {
    case event(AgentEvent)
    /// A `can_use_tool` request. `request` is what goes to clients (its input capped for the wire); `fullInput` is
    /// The provider's original input, which is what an allow response must echo back as `updatedInput`.
    case permission(PermissionRequest, fullInput: JSONValue)
    /// The provider asked the host something the daemon doesn't support; answer with `ProviderConnection.rejectUnsupported`.
    case unsupportedControlRequest(id: String, subtype: String)
    /// The provider withdrew a pending permission request (e.g. after an interrupt).
    case controlCancelled(requestID: String)
    /// A subagent or background command event; `TaskBook` merges it.
    case task(TaskSignal)
    /// The full list of live background tasks, to reconcile against.
    case liveTasks([LiveTask])
    /// Right before a turn's `turnCompleted`: a background task's notification started that turn, not a prompt (Claude:
    /// the result's `origin.kind` "task-notification"; the idle agent was woken for it, #484).
    case taskNotificationTurn
    /// Right before a turn's `turnCompleted`: the prompts (`TurnRequest.promptID`) that turn answered (Claude: the
    /// result's `user_message_uuids`), one folded into a turn already running included (#992).
    case answeredPrompts([String])
    /// The running turn (or the one the provider starts for it) took a delivered message (`ProviderConnection.delivery`,
    /// #1512): its `TurnRequest.promptID`.
    case deliveryRead(promptID: String)
    /// The provider's quick answer to a delivered message, said beside the turn (Claude: `quick_reply`).
    case quickReply(QuickReply)
    /// Right before a turn's `turnCompleted`: the provider refused the turn's model as not found (Claude
    /// `model_not_found` / 404 `not_found_error`, Codex `modelNotFound`), never another error (#814). The supervisor
    /// names the model and its layer (`Agent.modelProblem`).
    case modelUnavailable
    /// Tokens the context held after a top-level assistant message: input + cache reads + cache writes + output.
    case contextUsage(usedTokens: Int)
    /// The prompt cache TTL (seconds) a top-level assistant message's request wrote its cache with (Claude: 3600 or 300);
    /// absent when it wrote none. Arms idle compaction (`IdleCompactor`, #449).
    case cacheTTL(seconds: Int)
    /// The context window of the model that ran the turn (from the result's `modelUsage`).
    case contextWindow(Int, model: String?)
    /// The subscription windows a `rate_limit_event` reports (allowed events too); utilization is clamped to 0...1.
    case usageWindows(fiveHour: UsageWindow?, sevenDay: UsageWindow?)
    /// The provider's answer to a control request the daemon sent.
    case controlResponse(requestID: String, result: Result<JSONValue, ProviderFailure>)
}

/// A control request the provider answered with an error, or that got no answer in time (`timedOut`).
struct ProviderFailure: Error, Equatable, Sendable {
    var message: String
    /// No answer came within the request's timeout (`ControlChannel`): the provider may still be working on it.
    var timedOut = false
    /// The provider answered the request with an error (it refused it), as opposed to a timeout, the process ending or
    /// the request not being sent; set by the connection that decoded the answer. Only a refusal falls back
    /// (`HandshakeStep.fallback`), and never a `conflict`.
    var refused = false
    /// The provider refused because another process holds what the request asked for (Codex: another process is the
    /// thread's writer): its fallback would fork the conversation, so the step fails instead (the launch fails visibly
    /// and the next prompt tries again). Set by the connection that decoded the answer.
    var conflict = false

    /// What an unanswered request fails with.
    static let timeout = ProviderFailure(message: "timeout", timedOut: true)
}

/// Which of a connection's optional encode paths the provider supports, so the runner can fall back when one is missing.
struct ProviderCapabilities: Sendable, Equatable {
    /// Settings changes apply to a running process over the control channel (`setting(_:requestID:)`); without it the
    /// runner applies a change at the next launch instead.
    var liveSettings: Bool
    /// The provider runs background tasks the runner can list and stop (`stopTask(id:)`). Read by the UI / wire
    /// `ProviderInfo` (#220, #222); the runner has no reader yet.
    var backgroundTasks: Bool
    /// The provider can ask the person a question through a permission request (answered with `.answers`). Read by the
    /// UI / wire `ProviderInfo` (#220, #222); the runner has no reader yet.
    var askQuestion: Bool
    /// Settings ride on every prompt (`TurnRequest.settings`) instead of being sent to the running process: the runner's
    /// `apply` sends nothing, reports the change as `.effective` and keeps the process, and the next prompt carries it.
    var settingsPerTurn = false
    /// The provider answers each prompt under its `TurnRequest.requestID`; a failed answer ends the turn. Without it the
    /// id is fresh and unregistered (nothing is awaited).
    var answersPrompts = false
}

/// A request the daemon sends the provider whose answer it may read, named so the answer can be parsed
/// (`ProviderConnection.parse(_:for:)`).
enum ProviderRequestKind: Sendable, Equatable {
    /// The handshake that reports the model catalog, slash commands, plan and current permission mode (Claude: `initialize`).
    case initialize
    /// Reads the model and effort the process applies (Claude: `get_settings`).
    case getSettings
    /// Sets the model (Claude: `set_model`).
    case setModel
    /// Sets the effort (Claude: `apply_flag_settings` with an `effortLevel`).
    case setEffort
    /// Sets the permission mode and answers the mode now in force (Claude: `set_permission_mode`).
    case setPermissionMode
    /// Starts a new conversation on the running process (Codex: `thread/start`); answered with `ParsedResponse.threadReady`.
    case threadStart
    /// Continues a stored conversation (Codex: `thread/resume`); answered with `ParsedResponse.threadReady`.
    case threadResume
    /// Lists the models the provider offers (Codex: `model/list`).
    case modelList
}

/// One message sent right after spawn (before the first prompt), with the correlation id its answer comes back under.
struct HandshakeRequest: Sendable, Equatable {
    var kind: ProviderRequestKind
    /// Allocated by the caller (the runner's `ControlChannel`), so the answer resolves through it.
    var requestID: String
    /// The encoded message, newline included.
    var message: Data
}

/// One step of a handshake, written in order right after spawn.
enum HandshakeStep: Sendable, Equatable {
    /// A request. An `awaited` one is answered before the next step is written; its failure (an error answer, a timeout,
    /// the process ending) fails the launch before the prompt. Others are answered whenever, and a failed one changes
    /// nothing. `timeout` nil waits the runner's control timeout.
    case request(HandshakeRequest, awaited: Bool, timeout: Duration?)
    /// An awaited request with a second chance: when the provider answers `first` with an error, `otherwise` is sent and
    /// awaited in its place (Codex: a `thread/resume` the provider can't continue falls back to `thread/start`). A timeout
    /// or the process ending fails the launch as for any awaited request, and so does an error answer to `otherwise`.
    case fallback(HandshakeRequest, otherwise: HandshakeRequest, timeout: Duration?)
    /// A message nothing answers (a JSON-RPC notification), newline included.
    case notify(Data)
}

/// What a handshake is for: the conversation the launch starts or continues, the settings its flags carry and where it runs.
struct HandshakeContext: Sendable, Equatable {
    /// The conversation to continue (`resume`) or the id a new one starts under; nil: the provider names it.
    var conversationID: String?
    var resume: Bool
    var settings: AgentSettings?
    var workspace: URL
}

extension HandshakeContext {
    init(_ start: ConversationStart, settings: AgentSettings?, workspace: URL) {
        switch start {
        case .new(let id): self.init(conversationID: id, resume: false, settings: settings, workspace: workspace)
        case .resume(let id): self.init(conversationID: id, resume: true, settings: settings, workspace: workspace)
        }
    }
}

/// How a launch begins its conversation.
enum ConversationStart: Sendable, Equatable {
    /// A new conversation, under `id` when the daemon minted one (`AgentProvider.mintsConversationID`), else the provider
    /// names it and reports it (`.sessionIdentified`).
    case new(id: String?)
    /// Continues the stored conversation `id`.
    case resume(String)
}

/// One prompt to a running process.
struct TurnRequest: Sendable, Equatable {
    var text: String
    /// The resolved settings the process has now (its launch flags, then each reconcile); providers with
    /// `settingsPerTurn` send them with the prompt, others ignore them.
    var settings: AgentSettings?
    /// The id the answer comes back under: from the runner's `ControlChannel` when the connection `answersPrompts`, else
    /// a fresh unregistered one.
    var requestID: String
    /// The prompt's own id (a lowercase UUID), reported back with the result that answers it (`answeredPrompts`).
    var promptID: String? = nil
    /// The prompt's attachments with their stored files (#130); providers send `parts`, never `text` alone, when non-empty.
    var attachments: [ResolvedAttachment] = []
    /// The daemon's one-time note sent ahead of `text` (#758, `AgentNoteLog`); never part of the person's message.
    var preamble: String? = nil

    var parts: [PromptPart] {
        let parts = PromptSegments.parts(text, attachments: attachments)
        guard let preamble, !preamble.isEmpty else { return parts }
        if case .text(let first)? = parts.first { return [.text(preamble + first)] + parts.dropFirst() }
        return [.text(preamble)] + parts
    }

    /// `text` with the preamble ahead of it: what a provider sends as plain text when there are no attachments.
    var plainText: String { (preamble ?? "") + text }
}

/// A settings request to a running process: a change, or reading back what it applies.
enum ProviderSettingChange: Sendable, Equatable {
    case model(String)
    case effort(String)
    case permissionMode(String)
    /// Reads the applied model and effort (`ParsedResponse.settings`).
    case getSettings

    /// The request this change sends, which names how its answer is parsed.
    var kind: ProviderRequestKind {
        switch self {
        case .model: .setModel
        case .effort: .setEffort
        case .permissionMode: .setPermissionMode
        case .getSettings: .getSettings
        }
    }
}

/// The payload of a successful answer to a request the daemon sent (`ProviderOutput.controlResponse`'s success value).
/// A failed answer never reaches `parse`: the runner treats it as a refusal.
typealias ProviderResponse = JSONValue

/// What a successful answer says, per `ProviderRequestKind`. A garbled payload yields the same case with nothing in it.
enum ParsedResponse: Sendable, Equatable {
    /// An `initialize` answer. `catalog` (entries without a value skipped), `commands` and `commandDetails` (their
    /// descriptions and hints; both sanitized) may be empty; `plan` is reported by every successful answer, so nil clears
    /// a stored plan; `permissionMode` is the mode in force.
    case initialized(catalog: [ModelInfo], commands: [String], commandDetails: [SlashCommandDetail], plan: String?, permissionMode: String?)
    /// A `getSettings` answer: the model and effort the process applies (nil when it doesn't say).
    case settings(model: String?, effort: String?)
    /// A `setPermissionMode` answer: the mode now in force (nil when it doesn't say).
    case permissionMode(String?)
    /// An answer that carries nothing the daemon reads (`setModel`, `setEffort`).
    case acknowledged
    /// A `threadStart`/`threadResume` answer: the conversation's id and the settings it runs with (nil when not said).
    case threadReady(id: String, model: String?, effort: String?, permissionMode: String?)
}

/// One running provider process's codec, owned by `AgentRunner`: it builds every message the daemon writes to the
/// process and turns each output line into `ProviderOutput`s. It holds no I/O; the runner writes, reads and correlates
/// answers through its `ControlChannel` (whose ids it allocates and passes in where an answer is awaited).
protocol ProviderConnection: Sendable {
    var capabilities: ProviderCapabilities { get }
    /// The provider's name in what the runner tells the person ("Claude exited with status 1").
    var displayName: String { get }

    /// The process was spawned with `environment`; called once, before any line is decoded. The default does nothing.
    mutating func launched(environment: [String: String])

    /// One output line (without its newline). Malformed and unknown lines decode as the provider decides (Claude: an
    /// `.unrecognized` event); state across lines (streaming messages) lives in the connection.
    mutating func decode(line: Data) -> [ProviderOutput]

    /// A user prompt (a new turn).
    func prompt(_ turn: TurnRequest) -> Data
    /// `turn` as a message into the running turn (#1512); nil when the provider can't take one now. How its fate comes back:
    /// its answer (Codex), or `ProviderOutput.deliveryRead`.
    func delivery(_ turn: TurnRequest) -> Data?
    /// Whether the process that answered `initialize` with `response` takes `delivery` messages.
    func takesDeliveries(initialized response: ProviderResponse) -> Bool
    /// A message still unread when its turn ends starts a turn of its own in the provider, unasked (Claude).
    var runsUnreadDeliveries: Bool { get }
    /// Whether a refused delivery says this provider version has no such request, so none is tried again.
    func lacksDeliveries(_ failure: ProviderFailure) -> Bool
    /// Asks for the unread message `promptID` back, under `requestID`; nil when the provider can't give one back.
    func recall(promptID: String, requestID: String) -> Data?
    /// Whether a successful answer to `recall` says the message is back (false: the turn already read it).
    func wasRecalled(_ response: ProviderResponse) -> Bool
    /// Asks the current turn to stop. Fire and forget: the id is fresh (`percolator-<uuid>`) and no answer is awaited.
    func interrupt() -> Data
    /// `interrupt` under `requestID`, for a provider whose success answer means the request was taken but not that a
    /// turn will end (Claude: idle, it answers and prints no result). The default ignores the id: nothing is watched.
    func interrupt(requestID: String) -> Data
    /// The prompts (`TurnRequest.promptID`) an interrupt's success answer says are still to run.
    func stillQueued(afterInterrupt answer: JSONValue) -> [String]
    /// The answer to a permission request; `input` is the request's original (uncapped) input.
    func respond(requestID: String, decision: PermissionDecision, input: JSONValue) -> Data
    /// Refuses a provider request the daemon doesn't handle (`ProviderOutput.unsupportedControlRequest`).
    func rejectUnsupported(requestID: String, message: String) -> Data
    /// Asks the provider to stop a background task. Fire and forget, under a fresh `percolator-<uuid>` id; the task ends
    /// only when the provider reports it.
    func stopTask(id: String) -> Data
    /// The steps sent right after spawn for `context`, in send order, each request under an id from `newRequestID`
    /// (called once per request, in order). Only `awaited` requests are answered before the first prompt.
    func handshake(_ context: HandshakeContext, newRequestID: () async -> String) async -> [HandshakeStep]
    /// The request for `change` under `requestID`, or nil when the provider can't apply it to a running process (the
    /// runner then applies it at the next launch).
    func setting(_ change: ProviderSettingChange, requestID: String) -> Data?
    /// What a successful answer to a request of `kind` says.
    func parse(_ response: ProviderResponse, for kind: ProviderRequestKind) -> ParsedResponse

    /// Whether a conversation id the provider reported may be stored (it later goes into argv and transcript paths).
    func isValidConversationID(_ id: String) -> Bool
    /// Whether a failed turn's result text says the provider's login is no longer valid.
    func isAuthFailure(resultText: String) -> Bool
    /// Whether a crashed process's stderr says the provider's login is no longer valid.
    func isAuthFailure(stderr: String) -> Bool
    /// Whether the provider has an `accountCheck` (false, the default: the runner sends nothing and allocates no id).
    var hasAccountCheck: Bool { get }
    /// The request, under `requestID`, that asks the running process whether its login still holds; sent by the runner
    /// before each turn of an agent on a stored account, only when `hasAccountCheck`.
    func accountCheck(requestID: String) -> Data?
    /// Whether a successful answer to `accountCheck` says no one is signed in (anything else, or an answer it can't
    /// read, is false: the turn goes on).
    func accountCheckSaysSignedOut(_ response: ProviderResponse) -> Bool

    /// The process ended during a turn (`stopped`: the daemon stopped it; else it crashed or exited): the events that close
    /// what the turn left open, published before the stop's result or the process exit (Codex: its still-open tool rows,
    /// which no `item/completed` will close). Called once per such end; the default closes nothing.
    mutating func processEnded(stopped: Bool) -> [AgentEvent]

    /// A turn is about to be sent; `idleCompaction`: it is the daemon's idle compaction (#449, `AgentProvider.idleCompactionPrompt`),
    /// whose compaction notice says so. Holds until the next call; the default does nothing.
    mutating func beginTurn(idleCompaction: Bool)

    /// Whether `use` runs a shell command in its own child process of the provider's (#1101: a slot job is matched to
    /// it, `SlotCallMatcher`). The default: none (Codex runs its commands under the app-server).
    func isCommandCall(_ use: ToolUse) -> Bool
    /// Whether such a call was told to run in the background: its result comes while its process runs (#1669).
    func isBackgroundCommand(_ use: ToolUse) -> Bool
}

extension ProviderConnection {
    mutating func launched(environment: [String: String]) {}
    mutating func processEnded(stopped: Bool) -> [AgentEvent] { [] }
    func interrupt(requestID: String) -> Data { interrupt() }
    func stillQueued(afterInterrupt answer: JSONValue) -> [String] { [] }
    mutating func beginTurn(idleCompaction: Bool) {}
    func isCommandCall(_ use: ToolUse) -> Bool { false }
    func isBackgroundCommand(_ use: ToolUse) -> Bool { false }
    var hasAccountCheck: Bool { false }
    func delivery(_ turn: TurnRequest) -> Data? { nil }
    func takesDeliveries(initialized response: ProviderResponse) -> Bool { false }
    var runsUnreadDeliveries: Bool { false }
    func lacksDeliveries(_ failure: ProviderFailure) -> Bool { false }
    func recall(promptID: String, requestID: String) -> Data? { nil }
    func wasRecalled(_ response: ProviderResponse) -> Bool { false }
    func accountCheck(requestID: String) -> Data? { nil }
    func accountCheckSaysSignedOut(_ response: ProviderResponse) -> Bool { false }
}
