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
    /// The running turn takes messages (`Agent.deliversMidTurn`, #1512).
    public var deliversMidTurn: Bool

    public init(
        isTurnActive: Bool = false, lastExit: AgentExit? = nil, limit: AgentLimit? = nil,
        isWaiting: Bool = false, turnStartedAt: Date? = nil, modelProblem: AgentModelProblem? = nil, deliversMidTurn: Bool = false
    ) {
        self.modelProblem = modelProblem
        self.deliversMidTurn = deliversMidTurn
        self.isTurnActive = isTurnActive
        self.lastExit = lastExit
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
            isTurnActive: session.status == .running || session.status == .waiting, lastExit: agent.lastExit,
            limit: agent.limit, isWaiting: session.status == .waiting, turnStartedAt: agent.turnStartedAt,
            modelProblem: agent.modelProblem, deliversMidTurn: agent.deliversMidTurn == true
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
            if case let .user(message) = item, message.startsTurn,
               !message.text.hasPrefix("[") || !(message.attachments ?? []).isEmpty {
                return message
            }
        }
        return nil
    }

    /// The loaded top-level prompts' text, newest first, for the composer's ↑/↓ history (#613): every typed prompt (only
    /// the interrupt marker isn't), slash commands included, a repeat of the one before it collapsed. Text only: a
    /// sent prompt's attachment tokens are dropped (its attachments don't come back), and one that was only attachments
    /// has no entry.
    public var promptHistory: [String] {
        var history: [String] = []
        for item in items.reversed() {
            guard case let .user(message) = item, message.parentToolUseID == nil else { continue }
            guard !message.isInterruptMarker else { continue }
            let text = (message.attachments ?? []).isEmpty ? message.text : Self.droppingTokens(message.text)
            guard !text.isEmpty, history.last != text else { continue }
            history.append(text)
        }
        return history
    }

    /// Each line holding tokens loses them and the spaces they leave doubled (a line left empty goes); others stay as typed.
    private static func droppingTokens(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).compactMap { line -> Substring? in
            guard line.contains(ComposerAttachments.tokenRegex) else { return line }
            let words = line.replacing(ComposerAttachments.tokenRegex, with: "").split(separator: " ")
            return words.isEmpty ? nil : Substring(words.joined(separator: " "))
        }
        .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The last item that isn't output this build can't read (`unrecognized`) or a provider's informational line
    /// (`notice`), nor a message the turn read on its way (#1512), so none can change what the transcript appears to end with.
    public var lastRecognizedItem: (offset: Int, item: ConversationItem)? {
        for (offset, item) in items.enumerated().reversed() {
            switch item {
            case .unrecognized, .notice: continue
            case .user(let message) where message.midTurn == true: continue
            default: break
            }
            return (offset, item)
        }
        return nil
    }
}
