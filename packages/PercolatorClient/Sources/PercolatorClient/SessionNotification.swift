import Foundation
import PercolatorProtocol

/// The tool approval a waiting notification can be answered from: the agent holding it and its request id.
public struct ApprovalRef: Equatable, Hashable, Sendable {
    public let agent: AgentID
    public let request: String

    public init(agent: AgentID, request: String) {
        self.agent = agent
        self.request = request
    }
}

/// Something worth telling the person about a session: it needs them, finished, or stopped.
public struct SessionNotification: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case waiting, finished, stopped, limitReached, limitReset, terminal
        /// The session's agent reported its outcome (`session_report`, #698); `body` = its summary. Replaces `finished`.
        case reportedDone, reportedBlocked, reportedFailed
        /// The agent handed the next step to the person (`handoff`, #1120); `body` = that step.
        case reportedHandoff
        /// The merge queue (#1591): it asks for the person's approval, stands still, or gave work back to a session that
        /// can't take it; `body` = the daemon's words.
        case mergeQueueConsent, mergeQueuePaused, mergeQueueReturned
    }

    public let sessionID: SessionID
    public let kind: Kind
    public let sessionName: String
    public let projectName: String
    /// The exit message for `.stopped`; for `.waiting` on an approval, the request's short detail.
    public let detail: String?
    /// When the limit resets, for `.limitReached` (nil when unknown).
    public let resetsAt: Date?
    /// Which limit was reached, for `.limitReached`.
    public let limitKind: AgentLimit.Kind?
    /// For `.waiting` whose agent's pending request is a tool approval: that approval (nil for a question, or any other wait).
    public let approval: ApprovalRef?
    /// For `.waiting` whose agent's pending request is a question (#438): the request a notification's Reply declines;
    /// `detail` then holds the question's own wording.
    public let question: ApprovalRef?
    /// The approval's tool (e.g. `Bash`), for `.waiting` with `approval`; its short detail is `detail`.
    public let tool: String?
    /// For `.terminal`: the terminal that raised it (nil when the daemon sent none).
    public let terminalID: TerminalID?
    /// For `.terminal`: the daemon-sanitized text the terminal supplied (plain text, never markup); nil when it sent none.
    public let title: String?
    public let body: String?
    /// The agent it is about (ADR 0056): each agent's notification is its own. Nil for a terminal's and an older daemon's.
    public let agentID: AgentID?
    /// The agent's name, when its session has several.
    public let agentName: String?

    public init(
        sessionID: SessionID, kind: Kind, sessionName: String, projectName: String, detail: String?, resetsAt: Date? = nil,
        limitKind: AgentLimit.Kind? = nil, approval: ApprovalRef? = nil, tool: String? = nil,
        terminalID: TerminalID? = nil, title: String? = nil, body: String? = nil, question: ApprovalRef? = nil,
        agentID: AgentID? = nil, agentName: String? = nil
    ) {
        self.agentID = agentID
        self.agentName = agentName
        self.question = question
        self.terminalID = terminalID
        self.title = title
        self.body = body
        self.approval = approval
        self.tool = tool
        self.resetsAt = resetsAt
        self.limitKind = limitKind
        self.sessionID = sessionID
        self.kind = kind
        self.sessionName = sessionName
        self.projectName = projectName
        self.detail = detail
    }
}
