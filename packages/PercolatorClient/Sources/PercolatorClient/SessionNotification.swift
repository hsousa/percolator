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
    public enum Kind: Equatable, Sendable { case waiting, finished, stopped, limitReached, limitReset }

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
    /// For `.waiting` whose first pending request (`Session.firstPendingRequest`) is a tool approval: that approval
    /// (nil for a question first, or any other wait).
    public let approval: ApprovalRef?
    /// The approval's tool (e.g. `Bash`), for `.waiting` with `approval`; its short detail is `detail`.
    public let tool: String?

    public init(
        sessionID: SessionID, kind: Kind, sessionName: String, projectName: String, detail: String?, resetsAt: Date? = nil,
        limitKind: AgentLimit.Kind? = nil, approval: ApprovalRef? = nil, tool: String? = nil
    ) {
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
