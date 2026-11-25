import Foundation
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

    /// The usage limit the agent's account has reached, if any. A wait, not a failure: the turn is not active. It may be
    /// past its reset until the daemon's timer clears it; `AgentLimit.isActive(at:)` tells. Anything derived
    /// from it (badges, notifications) is computed when built or synced, so it can lag the reset until the next snapshot.
    public var limit: AgentLimit?

    /// The active turn is blocked on the person (an approval or a question), so the agent isn't working.
    public var isWaiting: Bool
    /// When the turn in flight began, by the daemon's clock; nil between turns and from a daemon that doesn't say.
    public var turnStartedAt: Date?
    /// The provider refused the model the last turn ran with, and where it came from (#814); nil when none.
    public var modelProblem: AgentModelProblem?

    public init(
        isTurnActive: Bool = false, lastExit: AgentExit? = nil, mode: AgentMode = .rendered, limit: AgentLimit? = nil,
        isWaiting: Bool = false, turnStartedAt: Date? = nil, modelProblem: AgentModelProblem? = nil
    ) {
        self.modelProblem = modelProblem
        self.isTurnActive = isTurnActive
        self.lastExit = lastExit
        self.mode = mode
        self.limit = limit
        self.isWaiting = isWaiting
        self.turnStartedAt = turnStartedAt
    }

    /// The activity of `agent` in `session` (one agent per session in v1, so the session's status is the agent's).
    public init(agent: AgentID, in session: Session?) {
        guard let session, let agent = session.agents.first(where: { $0.id == agent }) else {
            self.init()
            return
        }
        self.init(
            isTurnActive: session.status == .running || session.status == .waiting, lastExit: agent.lastExit, mode: agent.mode,
            limit: agent.limit, isWaiting: session.status == .waiting, turnStartedAt: agent.turnStartedAt,
            modelProblem: agent.modelProblem
        )
    }
}

extension Session {
    /// How many tasks the session's agents are running.
    public var runningTasks: Int { agents.reduce(0) { $0 + ($1.runningTasks ?? 0) } }
}

extension UserMessage {
    /// Claude Code's own interrupt marker, written into the transcript as a user line. The turn's "Interrupted" row says
    /// the same, so it draws no prompt bubble (it was not typed by the person).
    public var isInterruptMarker: Bool {
        guard attachments?.isEmpty ?? true else { return false }
        return text == "[Request interrupted by user]" || text == "[Request interrupted by user for tool use]"
    }
}

extension Conversation {
    /// The agent is blocked on the person (an approval or a question).
    public var isWaiting: Bool { !pendingRequests.isEmpty }

    /// The text of the most recent top-level prompt, for Retry.
    public var lastPrompt: String? { lastPromptMessage?.text }

    /// The most recent top-level prompt (text and attachments), for Retry. A bracketed text without attachments is a
    /// synthetic line ("[Request interrupted by user]"); one with attachments may start with its token (#130).
    public var lastPromptMessage: UserMessage? {
        for item in items.reversed() {
            if case let .user(message) = item, message.parentToolUseID == nil,
               !message.text.hasPrefix("[") || !(message.attachments ?? []).isEmpty {
                return message
            }
        }
        return nil
    }

    /// The last item that isn't output this build can't read (`unrecognized`) or a provider's informational line
    /// (`notice`), so neither can change what the transcript appears to end with.
    public var lastRecognizedItem: (offset: Int, item: ConversationItem)? {
        for (offset, item) in items.enumerated().reversed() {
            switch item {
            case .unrecognized, .notice: continue
            default: break
            }
            return (offset, item)
        }
        return nil
    }
}
