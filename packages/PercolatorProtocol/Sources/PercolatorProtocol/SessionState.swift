import Foundation

extension Session {
    /// The session's current pending request: the first agent (in agent order) holding one, whatever its kind. The ONE
    /// rule the client's sidebar row, the daemon's waiting notification (`NotificationPolicy`, #177) and
    /// `DaemonStore.respondToPending` share, so a notification's Allow / Deny never answers a request the row doesn't show.
    public var firstPendingRequest: (agent: AgentID, request: PendingRequestSummary)? {
        for agent in agents {
            if let request = agent.pendingRequest { return (agent.id, request) }
        }
        return nil
    }

    /// The first of this session's agents' limits that is still in force at `date`, if any. A stored limit may be past
    /// its reset until the daemon clears it, so this filters; anything built from it is as of `date`.
    public func activeLimit(at date: Date) -> AgentLimit? {
        agents.lazy.compactMap(\.limit).first { $0.isActive(at: date) }
    }
}
