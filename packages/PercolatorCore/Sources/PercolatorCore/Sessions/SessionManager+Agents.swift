import Foundation
import PercolatorProtocol

/// Adding, closing, reopening and naming a session's agents (#1454, ADR 0056). All of them are equal: none is refused a close
/// for being the first or the last. Everything that changes the list holds the session's operation guard, waiting for it: a
/// sibling's prompt starting is no reason to refuse.
extension SessionManager {
    /// `agent.create`: an agent with its first prompt, its tab last in its region (`Session.openingRegion(forAgent:)`). Everything is checked before anything
    /// changes (a refusal leaves no agent and keeps the uploaded files for a retry); a first prompt that can't start leaves
    /// the agent, reported as `promptError`, as `session.create` does.
    public func createAgent(_ params: AgentCreateParams) async throws -> SessionCreated {
        try await createAgent(params, addedBy: nil)
    }

    /// `addedBy`: the agent of the session that adds it (`+SpawnAgent`); its permission mode is then never looser than that
    /// one's, and the prompt isn't the person's. `promptSuffix` is added to the prompt as sent, never to the title.
    /// `title`: its automatic name; nil: one generated from the prompt, whose excerpt shows until then. `newID`: the daemon's
    /// own mint, for a caller that records it first.
    func createAgent(_ params: AgentCreateParams, addedBy adderID: AgentID?, promptSuffix: String = "", title: String? = nil, newID: AgentID? = nil) async throws -> SessionCreated {
        let attachments = params.attachments ?? []
        try Self.validateAttachmentList(attachments)
        guard !attachments.isEmpty || !params.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProtocolError(code: .invalidRequest, message: "The prompt is empty")
        }
        guard attachments.isEmpty || params.agentID != nil else {
            throw ProtocolError(code: .invalidRequest, message: "Attachments need the agent id they were uploaded under")
        }
        let (current, project) = try await claimForAgents(params.sessionID)
        defer { endAgentsOperation(on: params.sessionID) }

        let provider = try await resolveProvider(request: params.provider, project: project)
        let account = try await accountForNewSession(request: params.accountID, project: project, provider: provider)
        var settings = params.settings.flatMap { $0.isEmpty ? nil : $0 }
        if let settings { try await validateSettings(settings, provider: provider, project: project) }
        let id = params.agentID ?? newID ?? AgentID(host: hostID)
        // Held until the agent exists, so nothing else takes the pending id or its files meanwhile.
        guard agents.pendingClaims.claim(id) else { throw PendingAgentClaims.busy }
        defer { agents.pendingClaims.release(id) }
        var checked: [PromptAttachment] = []
        if params.agentID != nil {
            try await agents.requirePending(id)
            checked = try await agents.checkAttachments(attachments, agent: id, project: project.id)
        }

        if let adderID {
            guard let adder = current.agents.first(where: { $0.id == adderID }) else { throw Self.noAgent(adderID) }
            settings = try await cappedSettings(settings, provider: provider, adder: adder, project: project)
        }
        let timestamp = now()
        let agent = Agent(
            id: id, conversationID: nil, previousConversationIDs: [], settings: settings, provider: provider, accountID: account,
            title: title ?? Self.agentTitle(from: params.prompt), promptedAt: adderID == nil ? timestamp : nil, addedBy: adderID)
        let added = try await saveAgents(of: current.id) {
            $0.agents.append(agent)
            $0.lastActivityAt = timestamp
            $0.showAgentTab(id)
        }
        await brief(agent, in: added)
        var promptError: ProtocolError?
        promptingAgents[current.id] = id
        defer { promptingAgents[current.id] = nil }
        do {
            try await deliver(params.prompt + promptSuffix, attachments: checked, agent: id, in: added, project: project)
        } catch let error as ProtocolError {
            promptError = error
        } catch {
            promptError = ProtocolError(code: .internalError, message: "\(error)")
        }
        if title == nil { await namer?.start(agent: id, prompt: params.prompt) }
        return SessionCreated(session: await store.session(current.id) ?? added, promptError: promptError, agentID: id)
    }

    /// `agent.close`: the agent leaves the session with its tabs. Its record, conversation and queue (paused) are kept for
    /// `reopenAgent`. In a turn, or with background tasks running, it is refused `workRunning` unless `force`, which stops them.
    /// What waited for its next turn (child events, messages) goes to the agent that now takes it.
    /// `closer`: the agent whose tool closes it (one it added); nil = the person, whom the agent that added it hears of.
    public func closeAgent(_ params: AgentCloseParams, by closer: AgentID? = nil) async throws -> Session {
        let before = await store.session(containingAgent: params.agentID)
        let closed = try await close(params)
        if closer == nil, let agent = before?.agents.first(where: { $0.id == params.agentID }) {
            await noteAgentClosed(agent, name: await agentName(agent), in: closed)
        }
        if let before, let heir = closed.defaultAgent?.id, hasWaitingEvents(for: params.agentID, in: before) {
            await deliverChildEvents(to: closed.id, only: heir)
            await deliverSessionMessages(to: closed.id, only: heir)
        }
        return await store.session(closed.id) ?? closed
    }

    private func close(_ params: AgentCloseParams) async throws -> Session {
        guard let found = await store.session(containingAgent: params.agentID) else { throw Self.noAgent(params.agentID) }
        let (current, _) = try await claimForAgents(found.id, missingAllowed: true)
        defer { endAgentsOperation(on: found.id) }
        guard let agent = current.agents.first(where: { $0.id == params.agentID }) else { throw Self.noAgent(params.agentID) }
        if params.force != true {
            let inTurn = await agents.isInTurn(agent.id)
            let busy = await agents.isBusy([agent.id])
            if inTurn || busy || (agent.runningTasks ?? 0) > 0 {
                throw ProtocolError(code: .workRunning, message: "The agent is still working.")
            }
        }
        let armed = sendNowArmed.removeValue(forKey: agent.id)
        let wasPaused = await agents.queue(of: agent.id, in: current).paused
        await agents.setQueuePaused(true, agent: agent.id, in: current)
        // Out of the session first: what its process says while it stops is then no longer the session's news (no unread mark,
        // no "stopped" notification), and a failed save leaves the agent running.
        let closed: Session
        do {
            closed = try await saveAgents(of: current.id) {
                $0.closeAgent(params.agentID)
                $0.plan = $0.plan?.withoutAgents(askedBy: params.agentID)
            }
        } catch {
            sendNowArmed[agent.id] = armed
            await agents.setQueuePaused(wasPaused, agent: agent.id, in: current)
            throw error
        }
        await afterStop?()
        await agents.close(agent.id)
        stopSetupTest(askedBy: agent.id)
        return await store.session(current.id) ?? closed
    }

    /// `agent.reopen`: a closed agent back in its session, its tab last in its region and its queue still paused. An
    /// account removed since is cleared to the default one, as unarchiving a session does. It hears what waited for it: its
    /// children's news from while the session had no agents.
    public func reopenAgent(_ target: AgentTarget) async throws -> Session {
        let reopened = try await reopen(target)
        // Returned work nobody could take.
        await mergeQueue?.deliver(reopened.projectID)
        guard hasWaitingEvents(for: target.agentID, in: reopened) else { return reopened }
        await deliverChildEvents(to: reopened.id, only: target.agentID)
        await deliverSessionMessages(to: reopened.id, only: target.agentID)
        return await store.session(reopened.id) ?? reopened
    }

    private func reopen(_ target: AgentTarget) async throws -> Session {
        guard let found = await store.session(owningAgent: target.agentID) else { throw Self.noAgent(target.agentID) }
        let (current, _) = try await claimForAgents(found.id)
        defer { endAgentsOperation(on: found.id) }
        // Already open (two clients' ⇧⌘T): what was asked for.
        if current.agents.contains(where: { $0.id == target.agentID }) { return current }
        guard current.closedAgents?.contains(where: { $0.id == target.agentID }) == true else { throw Self.noAgent(target.agentID) }
        // The registry, not `account(_:)`: an account mid-removal whose removal then fails must keep its pin.
        let known = await Set(accounts.list().map(\.id))
        let timestamp = now()
        return try await saveAgents(of: current.id) {
            $0.lastActivityAt = timestamp
            $0.reopenAgent(target.agentID, knownAccounts: known)
        }
    }

    /// `agent.rename`: the person's name for an agent; nil or blank gives it its automatic one back.
    public func renameAgent(_ params: AgentRenameParams) async throws -> Session {
        guard let session = await store.session(containingAgent: params.agentID) else { throw Self.noAgent(params.agentID) }
        guard session.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(session.name) is archived") }
        let name = params.name.map(DeviceName.cleaned).flatMap { $0.isEmpty ? nil : $0 }
        return try await saveAgents(of: session.id) {
            guard let index = $0.agents.firstIndex(where: { $0.id == params.agentID }) else { return }
            $0.agents[index].name = name
        }
    }

    /// The automatic name of an agent whose conversation starts with `prompt`; nil when it says nothing (only files).
    static func agentTitle(from prompt: String) -> String? {
        let text = NameNormalizer.withoutAttachmentTokens(prompt).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return NameNormalizer.placeholderName(prompt: prompt, match: nil)
    }

    /// Names an agent from the prompt that just started its conversation, when it has no automatic name yet.
    func titleAgent(_ id: AgentID, from prompt: String, in session: Session) async {
        guard let agent = session.agents.first(where: { $0.id == id }), agent.conversationID == nil, agent.title == nil,
              let excerpt = Self.agentTitle(from: prompt) else { return }
        // An agent alone in a session still to be named takes that name (`rename`): one naming, not two.
        let sharesName = session.agents.count == 1 && (session.namePending == true || session.retitle != nil)
        let title = sharesName ? session.name : excerpt
        // Best effort: without it the tab shows the provider's name.
        _ = try? await saveAgents(of: session.id) {
            guard let index = $0.agents.firstIndex(where: { $0.id == id }) else { return }
            $0.agents[index].title = title
        }
        if !sharesName { await namer?.start(agent: id, prompt: prompt) }
    }

    /// What the namer needs to name `id` from `prompt` (#1621): nil when auto-naming is off, or the agent is gone or no longer
    /// shows that prompt's excerpt.
    func agentNamingContext(for id: AgentID, prompt: String) async -> NamingContext? {
        guard let session = await store.session(containingAgent: id), session.status != .archived,
              let agent = session.agents.first(where: { $0.id == id }), agent.title == Self.agentTitle(from: prompt),
              let project = await store.project(session.projectID) else { return nil }
        var context = await makeNamingContext(session: session, project: project)
        guard context.autoName.enabled else { return nil }
        context.account = agent.accountID
        context.provider = agent.resolvedProvider
        context.limited = agent.limit != nil
        return context
    }

    /// A generated name in place of `prompt`'s excerpt; anything else there by now (a conversation started over) wins. The
    /// person's own name is another field and always shows first.
    func applyGeneratedTitle(_ title: String, to id: AgentID, prompt: String) async {
        guard let session = await store.session(owningAgent: id) else { return }
        let excerpt = Self.agentTitle(from: prompt)
        // Best effort: without it the excerpt stays.
        _ = try? await store.updateSession(session.id) {
            guard let index = $0.agents.firstIndex(where: { $0.id == id }), $0.agents[index].title == excerpt else { return }
            $0.agents[index].title = title
        }
    }

    private func endAgentsOperation(on id: SessionID) {
        queueOperations.remove(id)
        endOperation(on: id)
    }

    /// The session under its operation guard, usable: not archived nor (unless `missingAllowed`) missing. The guard is held
    /// only when this returns, until `endAgentsOperation`; a prompt to another agent waits for it meanwhile.
    private func claimForAgents(_ id: SessionID, missingAllowed: Bool = false) async throws -> (Session, Project) {
        guard await store.session(id) != nil else { throw ProtocolError(code: .notFound, message: "No such session \(id)") }
        await waitForOperation(on: id)
        do {
            guard let current = await store.session(id), let project = await store.project(current.projectID) else {
                throw ProtocolError(code: .notFound, message: "No such session \(id)")
            }
            switch current.status {
            case .archived: throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived")
            case .missing where !missingAllowed: throw ProtocolError(code: .invalidRequest, message: "\(current.name)'s workspace is missing")
            default:
                queueOperations.insert(id)
                return (current, project)
            }
        } catch {
            endOperation(on: id)
            throw error
        }
    }

    /// One change to a session's agents, on disk before it returns: an agent that is stopped or prompted next must be found again
    /// after a crash.
    private func saveAgents(of id: SessionID, _ change: @escaping @Sendable (inout Session) -> Void) async throws -> Session {
        do {
            return try await store.updateSession(id, durable: true) { change(&$0) }
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the session: \(error.localizedDescription)")
        }
    }

    static func noAgent(_ id: AgentID) -> ProtocolError { ProtocolError(code: .notFound, message: "No such agent \(id)") }
}

extension Session {
    /// Shows `agent`'s tab: last in its region (`openingRegion(forAgent:)`), which opens if it was collapsed. A default layout
    /// already lists it in main.
    fileprivate mutating func showAgentTab(_ agent: AgentID) {
        let region = openingRegion(forAgent: agent), tab = Surface.agent(agent)
        if let layout, layout.region(of: tab) != nil { return }
        if layout == nil, region == .main { return }
        var layout = effectiveLayout
        for other in LayoutRegion.allCases { layout.setSurfaces(layout.surfaces(in: other).filter { $0 != tab }, in: other) }
        layout.setSurfaces(layout.surfaces(in: region) + [tab], in: region)
        switch region {
        case .main: break
        case .bottom: layout.bottomCollapsed = false
        case .side: layout.sideCollapsed = false
        }
        self.layout = layout
    }

    /// Moves `agent` to `closedAgents` as it is at rest: nothing live, unseen or waiting survives a close.
    fileprivate mutating func closeAgent(_ id: AgentID) {
        guard let index = agents.firstIndex(where: { $0.id == id }) else { return }
        var agent = agents.remove(at: index)
        agent.turn = nil
        agent.turnStartedAt = nil
        agent.pendingRequest = nil
        agent.runningTasks = nil
        agent.lastExit = nil
        agent.limit = nil
        agent.modelProblem = nil
        agent.deliversMidTurn = nil
        agent.unread = false
        closedAgents = (closedAgents ?? []) + [agent]
        if var layout {
            for region in LayoutRegion.allCases {
                let tabs = layout.surfaces(in: region), left = tabs.filter { $0 != .agent(id) && $0 != .tasks(id) }
                layout.setSurfaces(left, in: region)
                // A region this empties collapses, back at its default size, as when its last tab closes (`TabClose.emptying`).
                guard left.isEmpty, !tabs.isEmpty, !layout.isCollapsed(region) else { continue }
                switch region {
                case .main: break
                case .bottom: (layout.bottomCollapsed, layout.bottomFraction) = (true, SessionLayout.defaultBottomFraction)
                case .side: (layout.sideCollapsed, layout.sideFraction) = (true, SessionLayout.defaultSideFraction)
                }
            }
            self.layout = layout
        }
        followAgents()
    }

    fileprivate mutating func reopenAgent(_ id: AgentID, knownAccounts: Set<AccountID>) {
        guard let index = closedAgents?.firstIndex(where: { $0.id == id }), var agent = closedAgents?.remove(at: index) else { return }
        if closedAgents?.isEmpty == true { closedAgents = nil }
        if let pin = agent.accountID, !Account.isSystem(pin), !knownAccounts.contains(pin) { agent.accountID = nil }
        agents.append(agent)
        showAgentTab(id)
        followAgents()
    }

    /// The status follows the agents left (idle with none), unless something else decides it.
    private mutating func followAgents() {
        if status != .missing, status != .archived { status = AgentSupervisor.status(of: agents) }
    }
}
