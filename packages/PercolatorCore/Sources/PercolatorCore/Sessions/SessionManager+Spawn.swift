import Foundation
import PercolatorProtocol

/// What `session.spawn` did (#1069): the child, or an implicit plan item waiting for the person.
public enum SpawnOutcome: Sendable, Equatable {
    case created(SessionCreated)
    case pending(SpawnPending)
}

extension SessionManager {
    /// `session.spawn` (#699, ADR 0012; consent ADR 0032): a session's agent creates a child session. Depth 1: a child's
    /// spawn is refused (`permissionDenied`). Child defaults: the parent's project, a new worktree off `base` (else the
    /// default base) or the project root, the asking agent's (`agentID`: the calling tool's; nil: the
    /// session's default one) provider (unless `provider`) and account, named from the prompt. What happens to it is told to that agent.
    ///
    /// Never blocks on the person. Refused at once (`invalidRequest`) when the parent already has `maxLiveChildren` live
    /// children. Then: an unspent item of the approved plan that matches (provider, model, workspace) is spent and the
    /// child created; else the `allow` policy creates it; else it joins the pending plan as an implicit item (`.pending`;
    /// the daemon starts it on Allow). An approved plan with unspent items that don't match refuses it (`invalidRequest`):
    /// the agent matches an item or declares a new plan.
    ///
    /// `asAgent` (#1454, ADR 0056) adds an agent to the asking session itself instead (`+SpawnAgent`), under the same plan,
    /// policy and cap: its spent item names the asking session.
    public func spawnSession(_ params: SessionSpawnParams, agent agentID: AgentID? = nil) async throws -> SpawnOutcome {
        let request = try await checkedSpawn(params, agent: agentID)
        let parent = request.parent
        let slot = try await reserveChildSlot(of: parent)
        defer { releaseChildSlot(of: slot) }
        let childID = request.asAgent ? parent.id : SessionID(host: hostID)
        let claimed = SpawnClaim()
        _ = try await store.updateSession(parent.id, durable: true) { session in
            guard var plan = session.plan, plan.state == .approved,
                  let index = plan.items.firstIndex(where: { !$0.isSpent && !$0.isImplicit && request.matches($0, in: plan) }) else { return }
            plan.items[index].childID = childID
            claimed.itemID = plan.items[index].id
            session.plan = plan
        }
        if let itemID = claimed.itemID {
            let created = try await start(request, id: childID, spending: itemID)
            await clearSpentPlan(of: parent.id)
            return .created(created)
        }
        if await planApproval(for: parent, project: request.project) == .allow {
            return .created(try await start(request, id: childID, spending: nil))
        }
        return .pending(try await addImplicitItem(request))
    }

    /// The validated parts of a spawn, shared by a direct create and an implicit item started on Allow.
    struct SpawnRequest: Sendable {
        var params: SessionSpawnParams
        var parent: Session
        /// The parent's agent that asks: the child's defaults are its own, and it hears of the child. One that closed since
        /// still gives them.
        var starter: Agent?
        var prompt: String
        var completion: String?
        var root: Bool
        var base: String?
        var provider: ProviderID?
        var settings: AgentSettings
        /// The project the child works in (#1132): the requested one, else the parent's.
        var project: ProjectID
        /// An agent in the parent itself, not a session (#1454).
        var asAgent = false
        /// The added agent's automatic name (#1621), cleaned; nil: from its prompt.
        var name: String?

        var workspace: SpawnWorkspaceKind { asAgent ? .session : root ? .root : .worktree }
        /// The project as a plan item stores it: nil for the parent's own.
        var itemProject: ProjectID? { project == parent.projectID ? nil : project }

        /// An unspent item of `plan` covers this spawn: same project (nil = the parent's), effective provider (nil = that of the
        /// agent that declared the plan), model and workspace kind.
        func matches(_ item: SpawnPlanItem, in plan: SpawnPlan) -> Bool {
            let declared = parent.starter(plan.agentID)?.resolvedProvider
            return (item.projectID ?? parent.projectID) == project
                && (item.provider ?? declared) == (provider ?? starter?.resolvedProvider)
                && item.model == settings.model
                && item.workspace == workspace
        }
    }

    /// Validates a spawn before anything is asked or spent: prompt, completion, parent (exists, live, depth 1), model/effort.
    func checkedSpawn(_ params: SessionSpawnParams, agent agentID: AgentID?) async throws -> SpawnRequest {
        let prompt = params.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, prompt.utf8.count <= SessionSpawnParams.maxPromptBytes else {
            throw ProtocolError(code: .invalidRequest, message: "\(params.asAgent == true ? "An added agent" : "A spawned session") needs a prompt of at most \(SessionSpawnParams.maxPromptBytes) bytes")
        }
        let trimmedCompletion = params.completion?.trimmingCharacters(in: .whitespacesAndNewlines)
        let completion = trimmedCompletion?.isEmpty == false ? trimmedCompletion : nil
        guard (completion?.utf8.count ?? 0) <= SessionSpawnParams.maxCompletionBytes else {
            throw ProtocolError(code: .invalidRequest, message: "A completion request is at most \(SessionSpawnParams.maxCompletionBytes) bytes")
        }
        let asAgent = params.asAgent == true
        guard !asAgent || (params.base == nil && params.projectRoot == nil && params.projectID == nil) else {
            throw ProtocolError(code: .invalidRequest, message: "An agent works in this session's checkout: it takes no project, base or project root")
        }
        let name = params.name.map(DeviceName.cleaned).flatMap { $0.isEmpty ? nil : $0 }
        guard asAgent || name == nil else {
            throw ProtocolError(code: .invalidRequest, message: "Only an added agent takes a name: a session is named from its prompt")
        }
        let parent = try await spawningParent(params.sessionID, asker: agentID, forAgents: asAgent)
        let starter = parent.starter(agentID)
        let target = params.projectID ?? parent.projectID
        // A project that vanished meanwhile makes the create itself fail `notFound`; another one must exist now (#1132).
        let project = try await spawnTarget(target, of: parent)
        let root = params.projectRoot == true || project?.isGitRepository != true
        let base = params.base.flatMap { $0.isEmpty ? nil : $0 }
        // The child's own pick (#938), checked like the status bar's before the person is asked or a plan item spent.
        let provider = params.provider ?? (asAgent ? starter?.resolvedProvider : starter?.provider)
        let settings = AgentSettings(model: params.model, effort: params.effort)
        if !settings.isEmpty {
            try await validateSettings(settings, provider: await childProvider(provider, project: project), project: project)
        }
        return SpawnRequest(
            params: params, parent: parent, starter: starter, prompt: prompt, completion: completion, root: root, base: base,
            provider: params.provider, settings: settings, project: target, asAgent: asAgent, name: name
        )
    }

    /// The project a child starts in (#1132, ADR 0034): the parent's (nil when it vanished meanwhile), or another project
    /// already added on this host (`notFound` otherwise: a spawn never adds a project).
    func spawnTarget(_ target: ProjectID, of parent: Session) async throws -> Project? {
        let project = await store.project(target)
        guard project != nil || target == parent.projectID else {
            throw ProtocolError(code: .notFound, message: "No project \(target) on this host: name one session_list lists")
        }
        return project
    }

    /// The provider a child's model or effort is checked against: the chosen one (the child's, else its parent's), else the
    /// project default `session.create` would use.
    func childProvider(_ chosen: ProviderID?, project: Project?) async -> ProviderID {
        if let chosen { return chosen }
        guard let project else { return .claude }
        return await usableDefaultProvider(of: project) ?? .claude
    }

    /// Starts what `request` asks for: a child session `id`, or an agent in the parent.
    func start(_ request: SpawnRequest, id: SessionID, spending itemID: String?) async throws -> SessionCreated {
        do {
            return try await request.asAgent ? startAgent(request) : startChild(request, id: id)
        } catch {
            if let itemID { await unspend(itemID, of: request.parent.id) }
            throw error
        }
    }

    /// Creates the child (`id` minted by the caller, so a plan item can name it before the create).
    private func startChild(_ request: SpawnRequest, id: SessionID) async throws -> SessionCreated {
        let sharesAccount = request.itemProject == nil
            && (request.params.provider == nil || request.params.provider == request.starter?.resolvedProvider)
        var create = SessionCreateParams(
            projectID: request.project, name: "", workspace: request.root ? .root : .newWorktree(branch: nil, baseRef: request.base),
            // In another project, or on another provider, the default account applies (#1132), never the asking agent's pin.
            accountID: sharesAccount ? request.starter?.explicitAccountID : nil, prompt: request.prompt, autoName: true,
            provider: request.params.provider ?? request.starter?.provider,
            settings: request.settings.isEmpty ? nil : request.settings
        )
        create.sessionID = id
        return try await createSession(
            create, parentID: request.parent.id, startedBy: request.starter?.id,
            promptSuffix: request.completion.map { Self.completionInstruction($0) })
    }

    private func unspend(_ itemID: String, of parent: SessionID) async {
        _ = try? await store.updateSession(parent, durable: true) { session in
            guard let index = session.plan?.items.firstIndex(where: { $0.id == itemID }) else { return }
            session.plan?.items[index].childID = nil
        }
    }

    /// Refuses a spawn while `maxLiveChildren` are live (`liveChildren`), counted on the original session: a child session's
    /// agents count toward its parent's. Answers the session to release the slot of.
    ///
    /// Reserves a slot for the child or agent about to be created (counted with the live ones until `releaseChildSlot`), so
    /// concurrent spawns can't pass the cap; no await between the count and the reservation. A child counts twice while
    /// it is inserted and not yet released: errs on refusing.
    @discardableResult
    func reserveChildSlot(of parent: Session) async throws -> SessionID {
        var root = parent
        if let original = parent.parentID, let found = await store.session(original), found.status != .archived { root = found }
        let cap: Int
        if let project = await store.project(root.projectID) { cap = await configs.config(for: project).maxLiveChildren } else { cap = LiveChildrenCap.defaultValue }
        if await store.session(parent.id)?.status == .archived { throw ProtocolError(code: .invalidRequest, message: "The session is archived") }
        let live = await liveChildren(of: root.id) + startingChildren[root.id, default: 0]
        // Checked again with no await before the increment (#1268): an archive that began after `spawningParent` sees this
        // reservation or refuses it here.
        guard !archivingSessions.contains(parent.id), !archivingSessions.contains(root.id) else { throw Self.beingArchived }
        guard live < cap else {
            throw ProtocolError(
                code: .invalidRequest,
                message: "This session has \(live) live child sessions and added agents (the limit is \(cap)): wait until one reports done or failed, or archive or close one, then try again"
            )
        }
        startingChildren[root.id, default: 0] += 1
        return root.id
    }

    func releaseChildSlot(of parentID: SessionID) {
        let left = startingChildren[parentID, default: 1] - 1
        startingChildren[parentID] = left > 0 ? left : nil
    }

    /// What counts against `root`'s cap (ADR 0032, 0056): its attached children with an agent of their own unfinished, and
    /// every unfinished agent another agent added, in `root` and those children. What the person added never counts.
    func liveChildren(of root: SessionID) async -> Int {
        let children = await store.children(of: root).filter { $0.status != .archived }
        let sessions = children.count { $0.agents.contains { $0.addedBy == nil && Self.isUnfinished($0) } }
        let owners = await [store.session(root)].compactMap(\.self) + children
        return sessions + owners.flatMap(\.agents).count { $0.addedBy != nil && Self.isUnfinished($0) }
    }

    /// How every `completionInstruction` starts.
    static let completionLead = "\n\n[Percolator] When your work is finished, blocked or failed, call `session_report`;"

    /// The daemon-worded line appended to a child's first prompt (#943): the parent's authorisation at creation, so the child
    /// reports through `session_report` and never needs a `session_send` nobody approved. `completion` is one parent-written
    /// request; markup that could end the prompt's element is neutralised like a relayed message.
    static func completionInstruction(_ completion: String, forAgent: Bool = false) -> String {
        completionLead + " it reaches the "
            + "\(forAgent ? "agent that added" : "session that started") you, "
            + "so don't `session_send` for it. That \(forAgent ? "agent" : "session") asked you to include in the report: \(SessionMessage.quotedText(completion))"
    }

    /// `session.detach` (person-only, #704): the child stops being its parent's (`parentID` nil), saved at once and published
    /// as `session.upserted`. `notFound` for an unknown session, `invalidRequest` when it has no parent (so a second detach
    /// fails). A plan item it spent stays spent. The parent hears it once (`noteChildDetached`, #700).
    public func detachSession(_ sessionID: SessionID) async throws -> Session {
        guard let session = await store.session(sessionID) else { throw ProtocolError(code: .notFound, message: "No such session \(sessionID)") }
        guard let parent = session.parentID else { throw ProtocolError(code: .invalidRequest, message: "The session has no parent to detach from") }
        let detached = try await store.updateSession(sessionID, durable: true) { $0.clearParent() }
        await noteChildDetached(sessionID, from: parent, startedBy: session.parentAgentID)
        return detached
    }

    /// `session.stop` (#702): interrupts the turn of every agent in the session (an idle one is untouched). `notFound` for an
    /// unknown session. Scope (a tool's own attached children only) is `RequestHandler.allows`'s.
    public func stopSession(_ sessionID: SessionID) async throws -> Session {
        guard let session = await store.session(sessionID) else { throw ProtocolError(code: .notFound, message: "No such session \(sessionID)") }
        for agent in session.agents { try await agents.interrupt(agent.id) }
        return await store.session(sessionID) ?? session
    }

    /// The parent was archived (#702): its children stop being its own (`parentID` nil, saved at once, published as
    /// `session.upserted`) and keep running (`children: keep`, or none unfinished; `archive` archived them first, #1268). Nobody hears of it: the parent is archived, and its pending events and plan
    /// went with it.
    func detachChildren(of parent: SessionID) async {
        for child in await store.children(of: parent) {
            _ = try? await store.updateSession(child.id, durable: true) { $0.clearParent() }
        }
    }

    /// The parent a spawn or plan of `asker` runs for: it exists and isn't archived. Nesting (ADR 0056): an agent another agent
    /// added starts nothing; a child session starts no sessions, but its own agents may add agents (`forAgents`).
    func spawningParent(_ id: SessionID, asker: AgentID? = nil, forAgents: Bool = false) async throws -> Session {
        guard let parent = await store.session(id) else { throw ProtocolError(code: .notFound, message: "No such session \(id)") }
        guard parent.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "The session is archived") }
        guard !archivingSessions.contains(id) else { throw Self.beingArchived }
        if let asker, parent.ownedAgents.first(where: { $0.id == asker })?.addedBy != nil {
            throw ProtocolError(code: .permissionDenied, message: "An agent another agent added can't add agents or create sessions itself")
        }
        guard forAgents || parent.parentID == nil else {
            throw ProtocolError(
                code: .permissionDenied, message: "A session created by another session can't create sessions itself (it can add agents: agent_create)")
        }
        return parent
    }

    /// Agent text as the person sees it: whitespace runs and control/format characters collapsed, cut at `limit` characters.
    static func displayText(_ raw: String, limit: Int) -> String {
        // Control, format and line/paragraph separators (bidi overrides, zero-width) become spaces: the text is the agent's.
        let hidden: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator]
        let plain = String(String.UnicodeScalarView(raw.unicodeScalars.map { hidden.contains($0.properties.generalCategory) ? " " : $0 }))
        let line = plain.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return String(line.prefix(limit))
    }
}

extension Session {
    /// The agent (open or closed since) that asks for a child or declared a plan; the default one when it isn't known.
    func starter(_ agent: AgentID?) -> Agent? { ownedAgents.first { $0.id == agent } ?? defaultAgent }

    fileprivate mutating func clearParent() {
        parentID = nil
        parentAgentID = nil
    }
}

/// Set by a store mutation that ran on the store's actor, read after it returns.
final class SpawnClaim: @unchecked Sendable {
    var itemID: String?
    var refusal: ProtocolError?
    var plan: SpawnPlan?
}
