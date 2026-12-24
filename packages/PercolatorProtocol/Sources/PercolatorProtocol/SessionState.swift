import Foundation

extension Session {
    /// An agent has a finished turn no client has viewed yet.
    public var unread: Bool { agents.contains(where: \.unread) }

    /// The report of the session's agents the person should hear first (ADR 0056): blocked or failed, then a hand-off,
    /// then done; the newest of equals (the earlier agent on a tie). Nil when no agent has one.
    public var outcome: SessionOutcome? {
        agents.compactMap(\.outcome).reduce(nil) { best, next in
            guard let best else { return next }
            let (rank, bestRank) = (next.state.urgency, best.state.urgency)
            return rank > bestRank || (rank == bestRank && next.at > best.at) ? next : best
        }
    }

    /// The session's agent while it has exactly one: what a request or a row about the whole session can stand for.
    public var soleAgent: Agent? { agents.count == 1 ? agents[0] : nil }

    /// The agent that takes what names none (ADR 0056): the one the person last prompted, else the most recently active (one
    /// another agent added only when there is no other), else (nothing ran yet) the first added. Nil only without agents.
    public var defaultAgent: Agent? {
        Self.latest(\.promptedAt, of: agents) ?? Self.latest(\.activeAt, of: agents.filter { $0.addedBy == nil })
            ?? agents.first { $0.addedBy == nil } ?? Self.latest(\.activeAt, of: agents) ?? agents.first
    }

    /// Who takes something meant for `agent`: that agent while the session has it, else the default one.
    public func recipient(for agent: AgentID?) -> AgentID? {
        agents.contains { $0.id == agent } ? agent : defaultAgent?.id
    }

    /// The agent with the latest `date`, the earlier agent on a tie; nil when none has one.
    private static func latest(_ date: KeyPath<Agent, Date?>, of agents: [Agent]) -> Agent? {
        agents.reduce(nil) { best, next in
            guard let time = next[keyPath: date] else { return best }
            guard let bestTime = best?[keyPath: date] else { return next }
            return time > bestTime ? next : best
        }
    }

    /// The agent's own name: the person's, else, beside other agents, the one from its first prompt. Nil means the provider's
    /// name shows (an agent alone needs no other).
    public func name(of agent: AgentID) -> String? {
        guard let found = agents.first(where: { $0.id == agent }) else { return nil }
        return found.name ?? (agents.count > 1 ? found.title : nil)
    }

    /// Every agent the session holds, the closed ones last: what owns a conversation, a queue or files on disk.
    public var ownedAgents: [Agent] { agents + (closedAgents ?? []) }

    /// Clears the unread mark of `agent`, or of every agent when nil.
    public mutating func markSeen(_ agent: AgentID? = nil) {
        for index in agents.indices where agent == nil || agents[index].id == agent { agents[index].unread = false }
    }

    /// The session's current pending request: the first agent (in agent order) holding one, whatever its kind. The ONE
    /// rule for what the session as a whole waits on (the client's sidebar row, the needs-you count).
    public var firstPendingRequest: (agent: AgentID, request: PendingRequestSummary)? {
        for agent in agents {
            if let request = agent.pendingRequest { return (agent.id, request) }
        }
        return nil
    }

    /// What `agent` waits on; nil (news that names no agent): the session's `firstPendingRequest`. A notification is about
    /// one agent (ADR 0056), so everything about its request reads it here.
    public func pendingRequest(of agent: AgentID?) -> (agent: AgentID, request: PendingRequestSummary)? {
        guard let agent else { return firstPendingRequest }
        return agents.first { $0.id == agent }?.pendingRequest.map { (agent, $0) }
    }

    /// The first of this session's agents' limits that is still in force at `date`, if any. A stored limit may be past
    /// its reset until the daemon clears it, so this filters; anything built from it is as of `date`.
    public func activeLimit(at date: Date) -> AgentLimit? {
        agents.lazy.compactMap(\.limit).first { $0.isActive(at: date) }
    }
}

extension SessionOutcomeState {
    /// How soon the person should hear it, highest first.
    fileprivate var urgency: Int {
        switch self {
        case .blocked, .failed: 2
        case .handoff: 1
        case .done: 0
        }
    }
}
