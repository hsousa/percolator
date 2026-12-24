import Foundation

/// `agent.create`: another agent in an existing session, made with its first prompt (never before it). Added in 225 (#1454).
public struct AgentCreateParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    /// The new agent's id, minted by the client (`SessionCreateParams.agentID`'s rules): the pending id its files were
    /// uploaded under. Nil = the daemon mints one.
    public var agentID: AgentID?
    /// The first prompt; may be empty only with `attachments`.
    public var prompt: String
    public var attachments: [PromptAttachment]?
    /// Nil means the project's default (else `claude`).
    public var provider: ProviderID?
    /// Nil means the account a new session of that provider would get.
    public var accountID: AccountID?
    /// The agent's own settings, applied before its first prompt; nil fields keep the layered defaults.
    public var settings: AgentSettings?

    public init(
        sessionID: SessionID, agentID: AgentID? = nil, prompt: String, attachments: [PromptAttachment]? = nil, provider: ProviderID? = nil,
        accountID: AccountID? = nil, settings: AgentSettings? = nil
    ) {
        self.sessionID = sessionID
        self.agentID = agentID
        self.prompt = prompt
        self.attachments = attachments
        self.provider = provider
        self.accountID = accountID
        self.settings = settings
    }
}

/// `agent.close`: without `force`, an agent in a turn or with background tasks running is refused `workRunning`; with it, that
/// work is stopped. Added in 225 (#1454).
public struct AgentCloseParams: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var force: Bool?

    public init(agentID: AgentID, force: Bool? = nil) {
        self.agentID = agentID
        self.force = force
    }
}

/// `agent.rename`: nil or blank gives the agent its automatic name back. Added in 225 (#1454).
public struct AgentRenameParams: Codable, Hashable, Sendable {
    public var agentID: AgentID
    public var name: String?

    public init(agentID: AgentID, name: String?) {
        self.agentID = agentID
        self.name = name
    }
}
