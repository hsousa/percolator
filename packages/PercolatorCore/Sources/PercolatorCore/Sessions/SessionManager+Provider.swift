import Foundation
import PercolatorProtocol

extension SessionManager {
    /// `agent.setProvider` (#457): moves an agent to another provider. Allowed while the agent has no conversation (no
    /// current or earlier conversation id); its queued prompts move with it. A project home's started agent moves only with
    /// `clearConversation` (the person confirmed): the conversation is cleared as `clearAgent` clears it, then the provider
    /// changes. Anything else that started is `conversationStarted`: a conversation can't move between providers.
    /// The agent's own picks (`settings`, `effective`) and its account's `limit` go; the session is re-pinned to what a new session of the provider
    /// would get (`accountForNewSession`). Refused: archived/missing session (`invalidRequest`), a session with another
    /// agent (its pin would change under it; `invalidRequest`), an unregistered or unavailable target
    /// (`providerUnavailable`), an agent in a terminal (`inTerminal`) or busy (`turnActive`). The same provider is a no-op.
    public func setAgentProvider(_ params: AgentSetProviderParams) async throws -> Agent {
        guard let session = await store.session(containingAgent: params.agentID) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(params.agentID)")
        }
        try await beginOperation(on: session.id)
        defer { endOperation(on: session.id) }
        guard let current = await store.session(session.id), let agent = current.agents.first(where: { $0.id == params.agentID }),
              let project = await store.project(current.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(params.agentID)")
        }
        switch current.status {
        case .archived: throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived")
        case .missing: throw ProtocolError(code: .invalidRequest, message: "\(current.name)'s workspace is missing")
        default: break
        }
        guard agent.resolvedProvider != params.provider else { return agent }
        guard current.agents.count == 1 else {
            throw ProtocolError(code: .invalidRequest, message: "\(current.name) has more than one agent; its account can't change for one of them.")
        }
        let started = agent.conversationID != nil || !agent.previousConversationIDs.isEmpty
        let clears = started && params.clearConversation && project.homeSessionID == current.id
        if started, !clears {
            throw ProtocolError(
                code: .conversationStarted,
                message: "\(current.name)'s conversation has started; it can't move to another provider. Start a new session instead.")
        }
        try await checkClearable([agent], of: current)
        let info = await agents.providerInfo(params.provider, project: project)
        guard info.available else {
            throw ProtocolError(code: .providerUnavailable, message: info.unavailableReason ?? "\(info.displayName) isn't available")
        }
        let account = try await accountForNewSession(request: nil, project: project, provider: params.provider)
        // The process goes first: nothing may run under the old provider once the store names the new one.
        await agents.stopForProviderChange(agent.id)
        let updated: Session
        do {
            updated = try await store.updateSession(current.id) { session in
                if clears { Self.resetConversations(of: [params.agentID], in: &session) }
                guard let index = session.agents.firstIndex(where: { $0.id == params.agentID }) else { return }
                session.agents[index].provider = params.provider
                session.agents[index].settings = nil
                session.agents[index].effective = nil
                // A limit is the old account's (as `setSessionAccount`): the new pin starts with none and no reset timer.
                session.agents[index].limit = nil
                session.accountID = account
            }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the agent's provider: \(error.localizedDescription)")
        }
        if clears { await agents.finishClear(agent.id, in: updated) }
        await agents.dropLimitTimers(of: [agent.id], in: updated.id)
        guard let switched = updated.agents.first(where: { $0.id == params.agentID }) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(params.agentID)")
        }
        return switched
    }
}
