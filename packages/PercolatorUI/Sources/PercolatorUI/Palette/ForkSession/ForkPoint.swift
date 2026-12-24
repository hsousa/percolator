import PercolatorClient
import PercolatorProtocol

/// Where Fork Session… forks without a click on a reply (#917): the agent's latest forkable reply, the one the
/// transcript marks (`TranscriptBuilder.rows(markingForkPoints:)`: the last finished reply of each finished turn).
public enum ForkPoint {
    /// What Fork Session… forks for `agent` of `session`: its latest forkable reply, only while Fork is offered at all (a
    /// provider that can fork: `AgentSurfaceRules.offersFork`).
    public static func request(session: Session, agent: Agent, conversation: Conversation, provider: ProviderInfo?) -> ForkRequest? {
        guard AgentSurfaceRules.offersFork(provider: provider),
              let target = latest(in: conversation, activity: AgentActivity(agent: agent.id, in: session)) else { return nil }
        return ForkRequest(session: session, agentID: agent.id, target: target)
    }

    /// The agent Fork Session… forks in `session`: the focused one (`focus`, the scene's), else the default one
    /// (#917, #1084).
    public static func agent(of session: Session, focus: Surface?) -> Agent? {
        if case .agent(let id)? = focus, let focused = session.agents.first(where: { $0.id == id }) { return focused }
        return session.defaultAgent
    }

    /// Whether Fork… may apply to `agent` without building its transcript (a row menu, #1084): its provider can fork and
    /// it has a conversation. The fork point itself is found when picked (`request`).
    public static func mayFork(_ agent: Agent, provider: ProviderInfo?) -> Bool {
        AgentSurfaceRules.offersFork(provider: provider) && (agent.conversationID != nil || !agent.previousConversationIDs.isEmpty)
    }

    /// The newest forkable reply of `conversation` (loaded items only); nil when it has none yet, or a turn is running
    /// and no earlier turn ended in a reply.
    public static func latest(in conversation: Conversation, activity: AgentActivity) -> MessageTarget? {
        let rows = TranscriptBuilder.rows(from: conversation, activity: activity, markingForkPoints: true)
        for row in rows.reversed() {
            guard case .text(_, _, _, _, true) = row, let target = MessageTarget(row: row), target.messageID?.isEmpty == false
            else { continue }
            return target
        }
        return nil
    }
}
