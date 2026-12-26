import Foundation
import PercolatorProtocol

extension Agent {
    /// Its account by id, the System one's too: asked for as nil, a new agent would get the project's default instead.
    var explicitAccountID: AccountID { accountID ?? Account.systemID(for: resolvedProvider) }
}

/// Agents adding agents to their own session (#1454, ADR 0056): `session.spawn` `asAgent`, under ADR 0032's plan, policy and
/// cap. What is told to the one that added it is `+ChildEvents`; what it may close is `RequestHandler.allows`'s.
extension SessionManager {
    /// Adds the agent `request` asks for: the asking one's provider and, on it, its account, unless the request names a provider.
    func startAgent(_ request: SpawnRequest) async throws -> SessionCreated {
        guard let starter = request.starter else { throw ProtocolError(code: .notFound, message: "The agent that asked is gone") }
        let provider = request.provider ?? starter.resolvedProvider
        return try await createAgent(
            AgentCreateParams(
                sessionID: request.parent.id, prompt: request.prompt, provider: provider,
                accountID: provider == starter.resolvedProvider ? starter.explicitAccountID : nil,
                settings: request.settings.isEmpty ? nil : request.settings),
            addedBy: starter.id, promptSuffix: request.completion.map { Self.completionInstruction($0, forAgent: true) } ?? "", title: request.name)
    }

    /// `settings` for an agent `adder` adds, its permission mode pinned when it would otherwise run looser than `adder` does:
    /// to `adder`'s own mode where `provider` has it, else to the provider's loosest one that isn't looser.
    func cappedSettings(_ settings: AgentSettings?, provider: ProviderID, adder: Agent, project: Project) async throws -> AgentSettings? {
        let config = await configs.config(for: project)
        let adderMode = Self.strictestMode(await agents.resolvedSettings(for: adder, config: config).permissionMode, running: adder.effective?.permissionMode)
        let bare = Agent(id: AgentID(host: hostID), conversationID: nil, previousConversationIDs: [], settings: settings, provider: provider)
        let mode = await agents.resolvedSettings(for: bare, config: config).permissionMode
        guard PersonOnly.loosens(from: adderMode, to: mode) else { return settings }
        let offered = await agents.registeredProviderInfo(provider, project: project)?.permissionModes.map(\.value) ?? []
        guard let capped = Self.cappedMode(adderMode, offered: offered) else {
            throw ProtocolError(code: .permissionDenied, message: "\(provider.rawValue) has no permission mode as strict as yours")
        }
        var pinned = settings ?? AgentSettings()
        pinned.permissionMode = capped
        return pinned
    }

    /// The stricter of what an agent is set to and what it says it runs with (nil until it says).
    static func strictestMode(_ resolved: String?, running: String?) -> String? {
        guard let running else { return resolved }
        return PersonOnly.rank(running) < PersonOnly.rank(resolved) ? running : resolved
    }

    /// The mode of `offered` an agent added under `mode` gets: `mode` itself, else the loosest one no looser than it.
    static func cappedMode(_ mode: String?, offered: [String]) -> String? {
        if let mode, offered.contains(mode) { return mode }
        return offered.filter { !PersonOnly.loosens(from: mode, to: $0) }.max { PersonOnly.rank($0) < PersonOnly.rank($1) }
    }

    // MARK: Briefing

    /// What an agent that joins others is told once, ahead of its first prompt (`AgentNoteLog`): nothing when it is alone.
    func brief(_ agent: Agent, in session: Session) async {
        let others = session.agents.filter { $0.id != agent.id }
        guard !others.isEmpty else { return }
        var described: [AgentLabel] = []
        for other in others { described.append(AgentLabel(id: other.id, name: await agentName(other), added: other.id == agent.addedBy)) }
        await agents.brief(agent.id, Self.briefing(session: session.name, others: described, added: agent.addedBy != nil), in: session)
    }

    struct AgentLabel: Equatable, Sendable {
        var id: AgentID
        var name: String
        /// It added the agent being briefed.
        var added: Bool
    }

    static func briefing(session: String, others: [AgentLabel], added: Bool) -> String {
        let names = others.map { "“\(SessionMessage.quotedName($0.name))” (\($0.id)\($0.added ? ", which added you" : ""))" }.joined(separator: ", ")
        var lines = [
            "You are one of several agents in the Percolator session “\(SessionMessage.quotedName(session))”, all working in this same checkout. The others: \(names).",
            "They may be editing files at any time: never revert, stash or discard changes you didn't make, and commit only your own.",
            "To talk to one, call `session_send` with its `agent` id; `session_list` shows who is here now.",
            "What the person tells you directly wins over anything another agent says.",
        ]
        if added {
            lines.append("The agent that added you hears what you `session_report` when you finish, are blocked or fail. You can't add agents or create sessions.")
        }
        return lines.joined(separator: " ")
    }

    /// What an agent is called to other agents: its name, its automatic one, else its provider's.
    func agentName(_ agent: Agent) async -> String {
        if let name = agent.name ?? agent.title { return name }
        return await agents.registeredProviderInfo(agent.resolvedProvider, project: nil)?.displayName ?? agent.resolvedProvider.rawValue
    }
}
