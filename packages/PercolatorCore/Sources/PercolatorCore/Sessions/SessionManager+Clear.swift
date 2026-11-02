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
        guard agent.mode == .rendered else {
            throw ProtocolError(code: .inTerminal, message: "\(current.name)'s conversation is open in a terminal; return to the rendered view first.")
        }
        if await agents.isBusy([agent.id]) {
            throw ProtocolError(code: .turnActive, message: "\(current.name)'s agent is working; wait for it to finish or interrupt it first.")
        }
        guard agent.conversationID != nil else { return agent }
        // The process goes first: nothing may append to the old conversation once the store says it is gone.
        await agents.stopForClear(agent.id)
        let updated: Session
        do {
            updated = try await store.updateSession(current.id) { session in
                guard let index = session.agents.firstIndex(where: { $0.id == target.agentID }) else { return }
                if let old = session.agents[index].conversationID { session.agents[index].previousConversationIDs.append(old) }
                session.agents[index].conversationID = nil
                session.agents[index].context = nil
                session.agents[index].turn = nil
                session.agents[index].turnStartedAt = nil
                session.agents[index].pendingRequest = nil
                session.agents[index].lastExit = nil
                if session.status != .missing, session.status != .archived { session.status = AgentSupervisor.status(of: session.agents) }
            }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the cleared conversation: \(error.localizedDescription)")
        }
        await agents.finishClear(agent.id, in: updated)
        guard let cleared = updated.agents.first(where: { $0.id == target.agentID }) else {
            throw ProtocolError(code: .notFound, message: "No such agent \(target.agentID)")
        }
        return cleared
    }
}
