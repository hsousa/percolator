import Foundation
import PercolatorProtocol

/// Claude Code's stream-json control protocol as a `ProviderConnection`: one per `claude` process. A thin wrapper
/// over `ClaudeAdapter` (stream mode), forwarding to its statics, so every message and decoded line is what the adapter
/// gives.
struct ClaudeConnection: ProviderConnection {
    private var adapter = ClaudeAdapter()

    /// Claude applies settings live, runs background tasks and asks questions (`AskUserQuestion`).
    var capabilities: ProviderCapabilities {
        ProviderCapabilities(liveSettings: true, backgroundTasks: true, askQuestion: true, settingsPerTurn: false, answersPrompts: false)
    }

    var displayName: String { "Claude" }

    /// Each Bash call (a subagent's too) runs as its own `zsh -c` child of the CLI.
    func isCommandCall(_ use: ToolUse) -> Bool { use.name == "Bash" }
    func isBackgroundCommand(_ use: ToolUse) -> Bool { use.input["run_in_background"] == .bool(true) }

    mutating func launched(environment: [String: String]) {
        adapter.choseBareMode = ClaudeBareMode.isChosen(in: environment)
    }

    mutating func decode(line: Data) -> [ProviderOutput] {
        adapter.decode(line)
    }

    mutating func beginTurn(idleCompaction: Bool) {
        adapter.beginTurn(idleCompaction: idleCompaction)
    }

    /// The user message; settings are applied live and Claude doesn't answer prompts, so the turn is sent as text, plus image blocks with attachments.
    func prompt(_ turn: TurnRequest) -> Data {
        ClaudeAdapter.userMessage(turn)
    }

    func delivery(_ turn: TurnRequest) -> Data? { ClaudeAdapter.userMessage(turn, quickReply: true) }

    func takesDeliveries(initialized response: ProviderResponse) -> Bool {
        response["capabilities"]?.arrayValue?.contains(.string(ClaudeAdapter.quickReplyCapability)) ?? false
    }

    var runsUnreadDeliveries: Bool { true }

    func recall(promptID: String, requestID: String) -> Data? { ClaudeAdapter.cancelMessage(promptID, requestID: requestID) }

    func wasRecalled(_ response: ProviderResponse) -> Bool { response["cancelled"]?.boolValue ?? false }

    func interrupt() -> Data {
        interrupt(requestID: Self.freshRequestID())
    }

    func interrupt(requestID: String) -> Data {
        ClaudeAdapter.interrupt(requestID: requestID)
    }

    func stillQueued(afterInterrupt answer: JSONValue) -> [String] {
        answer["still_queued"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }

    func respond(requestID: String, decision: PermissionDecision, input: JSONValue) -> Data {
        ClaudeAdapter.permissionResponse(requestID: requestID, decision: decision, input: input)
    }

    func rejectUnsupported(requestID: String, message: String) -> Data {
        ClaudeAdapter.controlError(requestID: requestID, message: message)
    }

    func stopTask(id: String) -> Data {
        ClaudeAdapter.stopTask(requestID: Self.freshRequestID(), taskID: id)
    }

    /// `initialize`, then `get_settings`, neither awaited (the conversation is in the launch flags).
    func handshake(_ context: HandshakeContext, newRequestID: () async -> String) async -> [HandshakeStep] {
        let initializeID = await newRequestID()
        let settingsID = await newRequestID()
        return [
            .request(
                HandshakeRequest(kind: .initialize, requestID: initializeID, message: ClaudeAdapter.initialize(requestID: initializeID)),
                awaited: false, timeout: nil),
            .request(
                HandshakeRequest(kind: .getSettings, requestID: settingsID, message: ClaudeAdapter.getSettings(requestID: settingsID)),
                awaited: false, timeout: nil),
        ]
    }

    /// Every change applies live, so never nil.
    func setting(_ change: ProviderSettingChange, requestID: String) -> Data? {
        switch change {
        case .model(let model): ClaudeAdapter.setModel(model, requestID: requestID)
        case .effort(let effort): ClaudeAdapter.setEffort(effort, requestID: requestID)
        case .permissionMode(let mode): ClaudeAdapter.setPermissionMode(mode, requestID: requestID)
        case .getSettings: ClaudeAdapter.getSettings(requestID: requestID)
        }
    }

    func parse(_ response: ProviderResponse, for kind: ProviderRequestKind) -> ParsedResponse {
        switch kind {
        case .initialize:
            return .initialized(
                catalog: ClaudeAdapter.catalog(fromInitialize: response),
                commands: ClaudeAdapter.commands(fromInitialize: response),
                commandDetails: ClaudeAdapter.commandDetails(fromInitialize: response),
                plan: ClaudeAdapter.plan(fromInitialize: response),
                permissionMode: ClaudeAdapter.mode(fromInitialize: response)
            )
        case .getSettings:
            let applied = ClaudeAdapter.applied(fromGetSettings: response)
            return .settings(model: applied.model, effort: applied.effort)
        case .setPermissionMode:
            return .permissionMode(ClaudeAdapter.mode(fromSetPermissionMode: response))
        case .setModel, .setEffort, .threadStart, .threadResume, .modelList:
            return .acknowledged
        }
    }

    /// Claude session ids are UUIDs (`ClaudeLaunch.isValidSessionID`).
    func isValidConversationID(_ id: String) -> Bool {
        ClaudeLaunch.isValidSessionID(id)
    }

    /// Never in bare mode (#1642): it doesn't read the login, so signing in again wouldn't help.
    func isAuthFailure(resultText: String) -> Bool {
        !adapter.isBare && AuthFailureDetector.isAuthFailure(resultText)
    }

    func isAuthFailure(stderr: String) -> Bool {
        !adapter.isBare && AuthFailureDetector.isAuthFailure(stderr: stderr)
    }

    /// The id of a request nobody awaits (interrupt, stop task), as the runner minted them before the seam.
    private static func freshRequestID() -> String {
        "percolator-\(UUID().uuidString.lowercased())"
    }
}
