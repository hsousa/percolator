import PercolatorProtocol

/// What the daemon says an agent is doing, from `Session.status` and `Agent.lastExit` as `DaemonStore` mirrors them.
/// The transcript alone can't tell: a conversation rebuilt from Claude's transcript after a daemon restart has prompts
/// and answers but no turn results, so it would look mid-turn forever.
public struct AgentActivity: Equatable, Sendable {
    /// A turn is running or blocked on the person.
    public var isTurnActive: Bool
    /// Why the last turn ended abnormally (crash, launch failure, daemon restart); nil after a normal turn.
    public var lastExit: AgentExit?

    /// Where the conversation runs: rendered here, or handed off to a terminal (this view then follows it read-only).
    public var mode: AgentMode

    public init(isTurnActive: Bool = false, lastExit: AgentExit? = nil, mode: AgentMode = .rendered) {
        self.isTurnActive = isTurnActive
        self.lastExit = lastExit
        self.mode = mode
    }

    /// The activity of `agent` in `session` (one agent per session in v1, so the session's status is the agent's).
    public init(agent: AgentID, in session: Session?) {
        guard let session, let agent = session.agents.first(where: { $0.id == agent }) else {
            self.init()
            return
        }
        self.init(isTurnActive: session.status == .running || session.status == .waiting, lastExit: agent.lastExit, mode: agent.mode)
    }
}

extension Conversation {
    /// The agent is blocked on the person (an approval or a question).
    public var isWaiting: Bool { !pendingRequests.isEmpty }

    /// The text of the most recent top-level prompt, for Retry.
    public var lastPrompt: String? {
        for item in items.reversed() {
            if case let .user(message) = item, message.parentToolUseID == nil, !message.text.hasPrefix("[") { return message.text }
        }
        return nil
    }

    /// The last item that isn't output this build can't read (`unrecognized`), so unknown events can't change what the
    /// transcript appears to end with.
    public var lastRecognizedItem: (offset: Int, item: ConversationItem)? {
        for (offset, item) in items.enumerated().reversed() {
            if case .unrecognized = item { continue }
            return (offset, item)
        }
        return nil
    }
}
