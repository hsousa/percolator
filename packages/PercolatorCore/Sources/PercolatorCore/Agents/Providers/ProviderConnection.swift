import Foundation
import PercolatorProtocol

/// Core-internal name for a provider's model entry; the wire type is unchanged.
typealias ModelInfo = ClaudeModel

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
    /// Tokens the context held after a top-level assistant message: input + cache reads + cache writes + output.
    case contextUsage(usedTokens: Int)
    /// The context window of the model that ran the turn (from the result's `modelUsage`).
    case contextWindow(Int, model: String?)
    /// The subscription windows a `rate_limit_event` reports (allowed events too); utilization is clamped to 0...1.
    case usageWindows(fiveHour: UsageWindow?, sevenDay: UsageWindow?)
    /// The provider's answer to a control request the daemon sent.
    case controlResponse(requestID: String, result: Result<JSONValue, ProviderFailure>)
}

/// A control request the provider answered with an error.
struct ProviderFailure: Error, Equatable, Sendable {
    var message: String
}

/// Which of a connection's optional encode paths the provider supports, so the runner can fall back when one is missing.
struct ProviderCapabilities: Sendable, Equatable {
    /// Settings changes apply to a running process over the control channel (`setting(_:requestID:)`); without it the
    /// runner applies a change at the next launch instead.
    var liveSettings: Bool
    /// The provider runs background tasks the runner can list and stop (`stopTask(id:)`). Read by the UI / wire
    /// `ProviderInfo` (#220, #222); the runner has no reader yet.
    var backgroundTasks: Bool
    /// The provider can ask the person a question through a permission request (answered with `.answer`). Read by the
    /// UI / wire `ProviderInfo` (#220, #222); the runner has no reader yet.
    var askQuestion: Bool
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
}

/// One message sent right after spawn (before the first prompt), with the correlation id its answer comes back under.
struct HandshakeRequest: Sendable, Equatable {
    var kind: ProviderRequestKind
    /// Allocated by the caller (the runner's `ControlChannel`), so the answer resolves through it.
    var requestID: String
    /// The encoded message, newline included.
    var message: Data
}

/// A settings request to a running process: a change, or reading back what it applies.
enum SettingChange: Sendable, Equatable {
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
    /// An `initialize` answer. `catalog` (entries without a value skipped) and `commands` (sanitized) may be empty;
    /// `plan` is reported by every successful answer, so nil clears a stored plan; `permissionMode` is the mode in force.
    case initialized(catalog: [ModelInfo], commands: [String], plan: String?, permissionMode: String?)
    /// A `getSettings` answer: the model and effort the process applies (nil when it doesn't say).
    case settings(model: String?, effort: String?)
    /// A `setPermissionMode` answer: the mode now in force (nil when it doesn't say).
    case permissionMode(String?)
    /// An answer that carries nothing the daemon reads (`setModel`, `setEffort`).
    case acknowledged
}

/// One running provider process's codec, owned by `AgentRunner`: it builds every message the daemon writes to the
/// process and turns each output line into `ProviderOutput`s. It holds no I/O; the runner writes, reads and correlates
/// answers through its `ControlChannel` (whose ids it allocates and passes in where an answer is awaited).
protocol ProviderConnection: Sendable {
    var capabilities: ProviderCapabilities { get }

    /// One output line (without its newline). Malformed and unknown lines decode as the provider decides (Claude: an
    /// `.unrecognized` event); state across lines (streaming messages) lives in the connection.
    mutating func decode(line: Data) -> [ProviderOutput]

    /// A user prompt.
    func prompt(text: String) -> Data
    /// Asks the current turn to stop. Fire and forget: the id is fresh (`percolator-<uuid>`) and no answer is awaited.
    func interrupt() -> Data
    /// The answer to a permission request; `input` is the request's original (uncapped) input.
    func respond(requestID: String, decision: PermissionDecision, input: JSONValue) -> Data
    /// Refuses a provider request the daemon doesn't handle (`ProviderOutput.unsupportedControlRequest`).
    func rejectUnsupported(requestID: String, message: String) -> Data
    /// Asks the provider to stop a background task. Fire and forget, under a fresh `percolator-<uuid>` id; the task ends
    /// only when the provider reports it.
    func stopTask(id: String) -> Data
    /// The messages sent right after spawn, in send order, each under an id from `newRequestID` (called once per
    /// request, in order). None of their answers is waited for before the first prompt.
    func handshake(newRequestID: () async -> String) async -> [HandshakeRequest]
    /// The request for `change` under `requestID`, or nil when the provider can't apply it to a running process (the
    /// runner then applies it at the next launch).
    func setting(_ change: SettingChange, requestID: String) -> Data?
    /// What a successful answer to a request of `kind` says.
    func parse(_ response: ProviderResponse, for kind: ProviderRequestKind) -> ParsedResponse

    /// Whether a conversation id the provider reported may be stored (it later goes into argv and transcript paths).
    func isValidConversationID(_ id: String) -> Bool
    /// Whether a failed turn's result text says the provider's login is no longer valid.
    func isAuthFailure(resultText: String) -> Bool
    /// Whether a crashed process's stderr says the provider's login is no longer valid.
    func isAuthFailure(stderr: String) -> Bool
}
