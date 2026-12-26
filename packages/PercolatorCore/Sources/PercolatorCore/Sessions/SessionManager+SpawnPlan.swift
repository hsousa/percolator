import Foundation
import os
import PercolatorProtocol

private let planLogger = Logger(subsystem: "dev.percolator.daemon", category: "spawn-plan")

/// Spawn plans (#1069, ADR 0032): what an agent says it will start, approved once by the person (or the `allow` policy).
/// One plan per session, persisted on `Session.plan` (so a waiting card survives a restart), never expiring. The agent hears
/// every answer as a turn through the child-event queue (`ChildEvent.Kind.plan`).
extension SessionManager {
    /// Sessions with a pending plan the host may hold; a new one past it is refused (`personDenied`).
    static let maxPendingPlans = 8

    /// The policy for a child `session` starts in `project` (nil = its own; ADR 0032, 0034): its daemon-set grant (own
    /// project only), else the target project's override, else the host's setting.
    public func planApproval(for session: Session, project target: ProjectID? = nil) async -> PlanApproval {
        let target = target ?? session.projectID
        if target == session.projectID, let grant = session.spawnGrant { return grant }
        guard let project = await store.project(target) else { return .ask }
        if let override = project.planApproval { return override }
        return await configs.config(for: project).planApproval
    }

    /// `session.plan` (tool only): the agent declares the sessions it will start and the agents it will add to its own. Replaces the session's plan (a pending
    /// one's implicit requests are dropped and the agent is told); approved at once under the `allow` policy (an info row
    /// in the transcript), else pending until the person answers. Strict: 1...`SpawnPlan.maxItems` items, every title
    /// non-blank after cleaning, each model valid for its provider.
    public func planSessions(_ params: SessionPlanParams, agent agentID: AgentID? = nil) async throws -> SpawnPlan {
        let onlyAgents = !params.items.isEmpty && params.items.allSatisfy { $0.asAgent == true }
        let parent = try await spawningParent(params.sessionID, asker: agentID, forAgents: onlyAgents)
        let declarer = parent.starter(agentID)
        guard (1...SpawnPlan.maxItems).contains(params.items.count) else {
            throw ProtocolError(code: .invalidRequest, message: "A plan lists 1...\(SpawnPlan.maxItems) sessions or agents")
        }
        var items: [SpawnPlanItem] = []
        var targets: Set<ProjectID> = []
        for draft in params.items {
            let asAgent = draft.asAgent == true
            guard !asAgent || (draft.projectRoot == nil && draft.projectID == nil) else {
                throw ProtocolError(code: .invalidRequest, message: "An agent works in this session's checkout: it takes no project or project root")
            }
            let target = draft.projectID ?? parent.projectID
            let project = try await spawnTarget(target, of: parent)
            targets.insert(target)
            let title = Self.displayText(draft.title, limit: SpawnPlanItem.maxTitleLength)
            guard !title.isEmpty else { throw ProtocolError(code: .invalidRequest, message: "Every planned session or agent needs a title") }
            let model = draft.model?.trimmingCharacters(in: .whitespacesAndNewlines)
            let provider = draft.provider.flatMap { $0.rawValue.isEmpty ? nil : $0 }
            if let model {
                let effective = await childProvider(provider ?? (asAgent ? declarer?.resolvedProvider : declarer?.provider), project: project)
                try await validateSettings(AgentSettings(model: model), provider: effective, project: project)
            }
            items.append(SpawnPlanItem(
                id: UUID().uuidString, title: title, purpose: Self.displayText(draft.purpose, limit: SpawnPlanItem.maxPurposeLength),
                provider: provider, model: model,
                workspace: asAgent ? .session : draft.projectRoot == true || project?.isGitRepository != true ? .root : .worktree,
                projectID: target == parent.projectID ? nil : target
            ))
        }
        // One card for the whole plan: it asks if any item's project asks (ADR 0034).
        var policy = PlanApproval.allow
        for target in targets {
            if await planApproval(for: parent, project: target) == .ask { policy = .ask }
        }
        var plan = SpawnPlan(
            id: UUID().uuidString, summary: Self.displayText(params.summary, limit: SpawnPlan.maxSummaryLength), mode: params.mode,
            items: items, requestedAt: now(), agentID: declarer?.id
        )
        if policy == .allow {
            plan.state = .approved
            plan.approvedBy = .policy
        } else {
            try await checkPendingPlanRoom(for: parent.id)
        }
        let replaced = SpawnClaim()
        let stored = plan
        _ = try await store.updateSession(parent.id, durable: true) { session in
            replaced.plan = session.plan
            session.plan = stored
        }
        await noteReplaced(replaced.plan, by: declarer?.id, for: parent.id)
        if policy == .allow { postPlanNotice(Self.approvedByPolicyNotice(plan, projectNames: await projectNames()), to: declarer?.id) }
        return plan
    }

    /// A `session.spawn` nothing covers, under the `ask` policy: joins the pending plan (or opens one) as an implicit item
    /// carrying the full request.
    func addImplicitItem(_ request: SpawnRequest) async throws -> SpawnPending {
        let parentID = request.parent.id
        if await store.session(parentID)?.plan?.isPending != true { try await checkPendingPlanRoom(for: parentID) }
        let item = SpawnPlanItem(
            id: UUID().uuidString, title: Self.displayText(request.name ?? PromptExcerpt.make(request.prompt), limit: SpawnPlanItem.maxTitleLength), purpose: "",
            provider: request.params.provider, model: request.settings.model, workspace: request.workspace,
            projectID: request.itemProject, request: request.params, promptExcerpt: Self.displayText(request.prompt, limit: SpawnPlanItem.maxPurposeLength),
            agentID: request.starter?.id
        )
        let claim = SpawnClaim()
        let at = now()
        let names = await projectNames()
        _ = try await store.updateSession(parentID, durable: true) { session in
            if var plan = session.plan, plan.isPending {
                guard plan.items.count < SpawnPlan.maxItems else {
                    claim.refusal = ProtocolError(code: .personDenied, message: "Too many sessions and agents are waiting for the person's answer")
                    return
                }
                plan.items.append(item)
                session.plan = plan
            } else if let plan = session.plan, plan.state == .approved, !plan.unspentItems.isEmpty {
                let declared = plan.unspentItems.filter { !$0.isImplicit }
                let left = declared.map { Self.itemDescription($0, projectNames: names) }.joined(separator: "; ")
                claim.refusal = ProtocolError(
                    code: .invalidRequest,
                    message: declared.isEmpty
                        ? "What the person approved is still starting: try again once you've heard it started"
                        : "This doesn't match anything left in your approved plan (\(left)). Match one of them, or declare a new plan with session_plan (it replaces what's left)"
                )
                return
            } else {
                session.plan = SpawnPlan(id: UUID().uuidString, summary: "", items: [item], requestedAt: at, agentID: item.agentID)
            }
            claim.plan = session.plan
        }
        if let refusal = claim.refusal { throw refusal }
        guard let plan = claim.plan else { throw ProtocolError(code: .notFound, message: "No such session \(parentID)") }
        return SpawnPending(planID: plan.id, itemID: item.id)
    }

    /// `session.plan.answer` (person-only). Allow: the plan is approved and its implicit items start now (each failure is
    /// given back and reported); Deny: the plan ends. The agent hears either as a turn. `notFound` unless the session's
    /// plan is `planID` and still pending.
    public func answerPlan(_ params: SpawnPlanAnswerParams) async throws {
        let claim = SpawnClaim()
        let allow = params.answer == .allow
        guard let session = await store.session(params.sessionID), session.status != .archived else {
            throw ProtocolError(code: .notFound, message: "No such plan")
        }
        _ = try await store.updateSession(params.sessionID, durable: true) { session in
            guard let plan = session.plan, plan.id == params.planID, plan.isPending else { return }
            if allow, let shown = params.itemIDs, shown != plan.items.map(\.id) {
                claim.refusal = ProtocolError(code: .invalidRequest, message: "The plan changed since it was shown: look at it again")
                return
            }
            claim.plan = plan
            if allow {
                session.plan?.state = .approved
                session.plan?.approvedBy = .person
            } else {
                session.plan = nil
            }
        }
        if let refusal = claim.refusal { throw refusal }
        guard let plan = claim.plan else { throw ProtocolError(code: .notFound, message: "No such plan") }
        guard allow else {
            for asker in plan.askers {
                let asked = plan.implicitItems(of: asker)
                await notePlanEvent(.denied(summary: plan.summary(for: asker), implicit: asked.count { !$0.isAgent }, agents: asked.count(where: \.isAgent)), for: params.sessionID, agent: asker)
            }
            return
        }
        for asker in plan.askers {
            let declared = asker == plan.agentID ? plan.items.filter { !$0.isImplicit } : []
            await notePlanEvent(
                .approved(summary: plan.summary(for: asker), declared: declared.count { !$0.isAgent }, agents: declared.count(where: \.isAgent)),
                for: params.sessionID, agent: asker)
        }
        for item in plan.items where item.isImplicit {
            await startImplicit(item, planID: plan.id, of: params.sessionID)
        }
        await clearSpentPlan(of: params.sessionID)
    }

    /// Starts one approved implicit item: spent under the cap and the usual checks, or dropped with the reason told. Starts
    /// nothing once the plan `planID` ended or was replaced, or the item is gone or already spent.
    func startImplicit(_ item: SpawnPlanItem, planID: String, of parentID: SessionID) async {
        guard let params = item.request else { return }
        let childID = params.asAgent == true ? parentID : SessionID(host: hostID)
        do {
            let request = try await checkedSpawn(params, agent: item.agentID)
            let slot = try await reserveChildSlot(of: request.parent)
            defer { releaseChildSlot(of: slot) }
            let claimed = SpawnClaim()
            _ = try await store.updateSession(parentID, durable: true) { session in
                guard session.plan?.id == planID, session.plan?.state == .approved,
                      let index = session.plan?.items.firstIndex(where: { $0.id == item.id && !$0.isSpent }) else { return }
                session.plan?.items[index].childID = childID
                session.plan?.items[index].request = nil
                claimed.itemID = item.id
            }
            guard claimed.itemID != nil else { return }
            let created = try await start(request, id: childID, spending: item.id)
            let started: ChildEvent.PlanKind = if let agent = created.agentID.flatMap({ id in created.session.agents.first { $0.id == id } }) {
                .startedAgent(title: item.title, agent: agent.id, name: await agentName(agent), problem: created.promptError?.message)
            } else {
                .started(title: item.title, child: created.session.id, name: created.session.name, problem: created.promptError?.message)
            }
            await notePlanEvent(started, for: parentID, agent: item.agentID)
        } catch {
            planLogger.error("Couldn't start a planned session for \(parentID.local, privacy: .public): \(String(describing: error), privacy: .public)")
            // An archive under way (#1268) may still be refused: the approved item stays for a later `session.spawn`.
            if !Self.keepsPlanItem(after: error) {
                _ = try? await store.updateSession(parentID, durable: true) { session in session.plan?.items.removeAll { $0.id == item.id } }
            }
            let reason = (error as? ProtocolError)?.message ?? String(describing: error)
            await notePlanEvent(.startFailed(title: item.title, reason: reason), for: parentID, agent: item.agentID)
        }
    }

    /// A plan whose items are all spent (or gone) ends: `Session.plan` holds only what is pending or still to start.
    func clearSpentPlan(of sessionID: SessionID) async {
        _ = try? await store.updateSession(sessionID, durable: true) { session in
            guard let plan = session.plan, plan.state == .approved, plan.unspentItems.isEmpty else { return }
            session.plan = nil
        }
    }

    /// `session.revokePlan` (person-only): the plan ends, pending or approved; children already started keep running.
    /// The agent hears it. `notFound` for an unknown session.
    public func revokePlan(_ sessionID: SessionID) async throws -> Session {
        guard await store.session(sessionID) != nil else { throw ProtocolError(code: .notFound, message: "No such session \(sessionID)") }
        let claim = SpawnClaim()
        let updated = try await store.updateSession(sessionID, durable: true) { session in
            claim.plan = session.plan
            session.plan = nil
        }
        if let plan = claim.plan {
            for asker in plan.waitingAskers { await notePlanEvent(.revoked(summary: plan.summary(for: asker)), for: sessionID, agent: asker) }
        }
        return updated
    }

    /// `project.setPlanApproval` (person-only): the project's override, nil = the host's setting. `notFound` for an unknown project.
    public func setProjectPlanApproval(_ params: ProjectPlanApprovalParams) async throws -> Project {
        guard await store.project(params.projectID) != nil else { throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)") }
        return try await store.updateProject(params.projectID) { $0.planApproval = params.value }
    }

    /// Open plans the host holds, across sessions; refuses a new one past `maxPendingPlans` (this session's own excepted).
    private func checkPendingPlanRoom(for sessionID: SessionID) async throws {
        guard await store.pendingPlanCount(excluding: sessionID) < Self.maxPendingPlans else {
            throw ProtocolError(code: .personDenied, message: "Too many sessions are waiting for the person's answer to their plans")
        }
    }

    /// `agent`: the one it is about; nil = the session's default one.
    private func notePlanEvent(_ kind: ChildEvent.PlanKind, for parent: SessionID, agent: AgentID?) async {
        await enqueuePlanEvent(ChildEvent(childName: "", kind: .plan(kind), agent: agent), for: parent)
    }

    /// `declarer`'s new plan took `old`'s place: it hears which of its own waiting requests won't start; another agent whose
    /// plan or requests went with it hears that they are gone.
    private func noteReplaced(_ old: SpawnPlan?, by declarer: AgentID?, for parent: SessionID) async {
        guard let old, old.isPending || !old.unspentItems.isEmpty else { return }
        for asker in old.waitingAskers {
            guard asker == nil || asker == declarer else {
                await notePlanEvent(.replacedByAnother, for: parent, agent: asker)
                continue
            }
            let asked = old.isPending ? old.implicitItems(of: asker) : []
            guard !asked.isEmpty else { continue }
            await notePlanEvent(.replaced(count: asked.count { !$0.isAgent }, agents: asked.count(where: \.isAgent)), for: parent, agent: asker)
        }
    }

    /// The transcript's info row for a plan the `allow` policy approved (no turn: the tool's answer told the agent).
    private func postPlanNotice(_ text: String, to agent: AgentID?) {
        guard let agent else { return }
        agents.hub.publish(.notice(AgentNotice(level: .info, text: text, sentAt: now())), for: agent)
    }

    static func approvedByPolicyNotice(_ plan: SpawnPlan, projectNames: [ProjectID: String] = [:]) -> String {
        let lead = plan.summary.isEmpty ? "Plan approved by your settings" : "Plan approved by your settings: \(plan.summary)"
        let mode = plan.mode == .parallel ? "parallel" : "one at a time"
        let count = ChildEvent.startCount(sessions: plan.items.count { !$0.isAgent }, agents: plan.items.count(where: \.isAgent))
        return "\(lead) (\(count), \(mode))\n"
            + plan.items.map { item in
                let place = item.projectID.map { " (in \(projectNames[$0] ?? $0.description))" } ?? ""
                return "- \(item.title)\(place)\(item.purpose.isEmpty ? "" : ": \(item.purpose)")"
            }.joined(separator: "\n")
    }

    /// Every project's name by id: items in another project (#1132) name it to the agent and the person.
    func projectNames() async -> [ProjectID: String] {
        Dictionary(await store.snapshot.projects.map { ($0.id, $0.name) }) { first, _ in first }
    }

    /// One unspent item as the agent reads it in a refusal.
    static func itemDescription(_ item: SpawnPlanItem, projectNames: [ProjectID: String] = [:]) -> String {
        var parts = ["“\(item.title)”", item.isAgent ? "agent in this session" : item.workspace == .root ? "project root" : "worktree"]
        if let project = item.projectID { parts.append("project \(projectNames[project] ?? project.description)") }
        if let provider = item.provider { parts.append("provider \(provider.rawValue)") }
        if let model = item.model { parts.append("model \(model)") }
        return parts.joined(separator: ", ")
    }
}

extension SpawnPlan {
    /// The agents the plan speaks for, each once: the one that declared it, then those whose requests joined it. Nil = not
    /// known (a plan from before agents were recorded).
    var askers: [AgentID?] {
        items.filter(\.isImplicit).map(\.agentID).reduce(into: [agentID]) { if !$0.contains($1) { $0.append($1) } }
    }

    /// The `askers` something still waits for: the plan's answer, or a session that hasn't started. One whose sessions all
    /// started has nothing to hear when the plan goes.
    var waitingAskers: [AgentID?] {
        let declaredWaits = isPending || unspentItems.contains { !$0.isImplicit }
        return askers.filter { asker in (asker == agentID && declaredWaits) || implicitItems(of: asker).contains { !$0.isSpent } }
    }

    /// Without the agents `closed` asked for and still waits to add: only an open agent can add one. Nil when nothing is left.
    func withoutAgents(askedBy closed: AgentID) -> SpawnPlan? {
        var left = self
        left.items.removeAll { $0.isImplicit && $0.isAgent && !$0.isSpent && $0.agentID == closed }
        guard left.items.count < items.count else { return self }
        return (isPending ? left.items : left.unspentItems).isEmpty ? nil : left
    }

    func implicitItems(of agent: AgentID?) -> [SpawnPlanItem] { items.filter { $0.isImplicit && $0.agentID == agent } }

    /// The plan's summary, as its declarer hears it; another agent never declared one.
    func summary(for agent: AgentID?) -> String { agent == agentID ? summary : "" }
}
