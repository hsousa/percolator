import Foundation
import PercolatorProtocol

/// The agents of a session (#1454, ADR 0056): the person adds, closes, reopens and names them.
extension DaemonStore {
    /// Adds an agent with its first prompt (`agent.create`). A first turn that can't start leaves the agent, reported as
    /// `promptError`; a refusal throws and adds none. `onListed` runs once when the agent first shows in its session, before
    /// the answer; its prompt shows (faded) in its transcript from then on.
    @discardableResult
    public func createAgent(_ params: AgentCreateParams, onListed: (@MainActor (Session) -> Void)? = nil) async throws -> CreatedSession {
        var params = params
        let agent = params.agentID ?? AgentID(host: params.sessionID.host)
        params.agentID = agent
        let first = StartingPrompts.message(text: params.prompt, attachments: params.attachments)
        agentWaiters[agent] = { [weak self] session in
            if let first { self?.startingPrompts.set(first, for: agent) }
            onListed?(session)
        }
        defer { agentWaiters[agent] = nil }
        do {
            guard case .sessionCreated(let created) = try await send(.agentCreate(params)) else { throw ClientError.unexpectedResponse }
            // The answer came before the session's event.
            if agentWaiters[agent] != nil { setSession(created.session) }
            if created.promptError != nil { startingPrompts.remove(agent) }
            return CreatedSession(session: created.session, promptError: created.promptError, agentID: agent)
        } catch {
            startingPrompts.remove(agent)
            throw error
        }
    }

    /// Closes an agent with its tabs (`agent.close`): kept for `reopenAgent`. Refused `workRunning` while it works or has
    /// background tasks running, unless `force`, which stops them.
    @discardableResult
    public func closeAgent(_ id: AgentID, force: Bool = false) async throws -> Session {
        try await session(from: .agentClose(AgentCloseParams(agentID: id, force: force ? true : nil)))
    }

    /// Brings a closed agent back into its session (`agent.reopen`), its tab last in main and its queue paused.
    @discardableResult
    public func reopenAgent(_ id: AgentID) async throws -> Session {
        try await session(from: .agentReopen(AgentTarget(agentID: id)))
    }

    /// Names an agent (`agent.rename`); nil or blank gives it its automatic name back.
    @discardableResult
    public func renameAgent(_ id: AgentID, name: String?) async throws -> Session {
        try await session(from: .agentRename(AgentRenameParams(agentID: id, name: name)))
    }

    private func session(from request: Request) async throws -> Session {
        guard case .session(let session) = try await send(request) else { throw ClientError.unexpectedResponse }
        return session
    }
}
