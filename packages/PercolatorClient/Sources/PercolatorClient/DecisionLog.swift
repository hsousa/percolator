import PercolatorProtocol

/// What a tool row shows once the person answered its approval (#941): the card leaves, the call's row carries the mark.
public enum DecisionMark: String, Hashable, Sendable {
    case allowed, allowedAlways, denied, released, dropped
}

/// The answers the person gave in one agent's session, kept in memory (never persisted: a restart shows the daemon's own
/// `denial`s only), by the tool call each one answered. A tool approval names its call (`toolUseID`); a spawn or held-message
/// answer carries no call id, so it marks the newest `session_create` / `session_send` call still without a result.
public struct DecisionLog: Equatable, Sendable {
    public private(set) var tools: [String: DecisionMark] = [:]

    public init() {}

    /// A tool approval's answer; a request with no tool-use id or a question's answers leave nothing.
    public mutating func recordTool(toolUseID: String?, decision: PermissionDecision) {
        guard let toolUseID else { return }
        switch decision {
        case .allow: tools[toolUseID] = .allowed
        case .deny: tools[toolUseID] = .denied
        case .answers: break
        }
    }

    /// A spawn approval's answer: marks the agent's newest open spawn call.
    public mutating func recordSpawn(allowed: Bool, in conversation: Conversation) {
        record(allowed ? .allowed : .denied, onCallMatching: Self.isSpawnCall, in: conversation)
    }

    /// A held message's answer: marks the agent's newest open send call.
    public mutating func recordHeld(released: Bool, in conversation: Conversation) {
        record(released ? .released : .dropped, onCallMatching: Self.isSendCall, in: conversation)
    }

    /// `session_create` is the MCP tool behind a spawn approval (ADR 0012); `session_spawn` is matched too.
    static func isSpawnCall(_ name: String) -> Bool { name.hasSuffix("session_create") || name.hasSuffix("session_spawn") }
    static func isSendCall(_ name: String) -> Bool { name.hasSuffix("session_send") }

    private mutating func record(_ mark: DecisionMark, onCallMatching matches: (String) -> Bool, in conversation: Conversation) {
        for case .assistant(let message) in conversation.items.reversed() {
            for case .toolUse(let call) in message.blocks.reversed()
            where matches(call.name) && conversation.toolResults[call.id] == nil && tools[call.id] == nil {
                tools[call.id] = mark
                return
            }
        }
    }
}
