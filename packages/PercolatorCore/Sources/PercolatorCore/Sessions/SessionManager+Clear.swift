import Foundation
import PercolatorProtocol

extension SessionManager {
    /// `/clear`: the agent gets a fresh Claude session in the same tab. Refused for an archived or missing session
    /// (`invalidRequest`), an agent in a terminal (`inTerminal`) and a busy agent, running or waiting on an approval
    /// (`turnActive`; it never interrupts). An agent with no Claude conversation yet is returned unchanged. The old Claude id
    /// moves to `previousConversationIDs` (which grows with every clear, as it does for claude's own `/clear` and a fork) and
    /// its transcript stays on disk; the next prompt mints a new id. With no id the session's account pin is unlocked again,
    /// like a session never prompted. The usage limit stays (it belongs to the account) and so does `Session.unread`. If saving
    /// the state fails after the process stopped, the agent stays stopped with its old id: the next prompt relaunches it.
    /// `setSessionAccount`'s restart switch clears every started agent the same way (`checkClearable`, `resetConversations`).
    public func clearAgent(_ target: AgentTarget) async throws -> Agent {
        guard let session = await store.session(containingAgent: target.agentID) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(target.agentID)")
        }
        try await beginOperation(on: session.id)
        defer { endOperation(on: session.id) }
        // Re-read under the guard: an archive may have completed since the lookup.
        guard let current = await store.session(session.id), let agent = current.agents.first(where: { $0.id == target.agentID }) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(target.agentID)")
        }
        switch current.status {
        case .archived: throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived")
        case .missing: throw ProtocolError(code: .invalidRequest, message: "\(current.name)'s workspace is missing")
        default: break
        }
        try await checkClearable([agent], of: current)
        guard agent.conversationID != nil else { return agent }
        // The process goes first: nothing may append to the old conversation once the store says it is gone.
        await agents.stopForClear(agent.id)
        let updated: Session
        do {
            updated = try await store.updateSession(current.id) { Self.resetConversations(of: [target.agentID], in: &$0) }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the cleared conversation: \(error.localizedDescription)")
        }
        await agents.finishClear(agent.id, in: updated)
        guard let cleared = updated.agents.first(where: { $0.id == target.agentID }) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(target.agentID)")
        }
        return cleared
    }

    /// The store side of clearing (`clearAgent`, and `setSessionAccount`'s restart switch, so the two can't drift): each of
    /// these agents' Claude id moves to `previousConversationIDs`, and its conversation's context, turn and last exit go; then
    /// the status follows the agents (unless the session is missing or archived).
    static func resetConversations(of agentIDs: Set<AgentID>, in session: inout Session) {
        for index in session.agents.indices where agentIDs.contains(session.agents[index].id) {
            if let old = session.agents[index].conversationID { session.agents[index].previousConversationIDs.append(old) }
            session.agents[index].conversationID = nil
            session.agents[index].context = nil
            session.agents[index].turn = nil
            session.agents[index].turnStartedAt = nil
            session.agents[index].pendingRequest = nil
            session.agents[index].lastExit = nil
        }
        if session.status != .missing, session.status != .archived { session.status = AgentSupervisor.status(of: session.agents) }
    }

    /// `clearAgent`'s refusals for agents about to be cleared, checked for all of them before anything changes: one in a
    /// terminal is `inTerminal`, one busy (running, or waiting on an approval) `turnActive`.
    func checkClearable(_ agents: [Agent], of session: Session) async throws {
        guard agents.allSatisfy({ $0.mode == .rendered }) else {
            throw ProtocolError(code: .inTerminal, message: "\(session.name)'s conversation is open in a terminal; return to the rendered view first.")
        }
        if await self.agents.isBusy(agents.map(\.id)) {
            throw ProtocolError(code: .turnActive, message: "\(session.name)'s agent is working; wait for it to finish or interrupt it first.")
        }
    }
}
