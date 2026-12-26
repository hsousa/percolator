import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Agents that add agents to their own session (#1454, ADR 0056): ADR 0032's plan, policy and cap, never looser than the
/// one that adds, one level deep, and what each hears of the other.
@Suite(.timeLimit(.minutes(1))) struct AgentsAddingAgentsTests {
    private struct Rig: Sendable {
        let f: ManagerFixture
        let session: Session
        var adder: AgentID { session.agents[0].id }

        func now() async throws -> Session { try #require(await f.store.session(session.id)) }
        func agent(_ id: AgentID) async throws -> Agent { try #require(try await now().ownedAgents.first { $0.id == id }) }
        func edit(_ change: @escaping @Sendable (inout Session) -> Void) async throws { try await f.store.updateSession(session.id, change) }
        func spawn(_ prompt: String = "review the diff", from asker: AgentID? = nil, in place: SessionID? = nil, provider: ProviderID? = nil,
                   model: String? = nil, completion: String? = nil, asAgent: Bool? = true, name: String? = nil) async throws -> SpawnOutcome {
            try await f.manager.spawnSession(SessionSpawnParams(
                sessionID: place ?? session.id, prompt: prompt, projectRoot: asAgent == true ? nil : true, provider: provider, model: model,
                completion: completion, asAgent: asAgent, name: name), agent: asker ?? adder)
        }
        /// An agent the first one added.
        func add(_ prompt: String = "review the diff", from asker: AgentID? = nil, completion: String? = nil, name: String? = nil) async throws -> AgentID {
            guard case .created(let created) = try await spawn(prompt, from: asker, completion: completion, name: name) else { throw CocoaError(.featureUnsupported) }
            return try #require(created.agentID)
        }
        func report(_ agent: AgentID, _ summary: String, _ state: SessionOutcomeState = .done) async throws {
            _ = try await f.manager.reportSession(SessionReportParams(sessionID: session.id, state: state, summary: summary), agent: agent)
        }
        func ran(_ agent: AgentID) async -> Bool {
            await TerminalProbe.eventually { await f.store.session(session.id)?.agents.first { $0.id == agent }?.unread == true }
        }
        func script(_ launches: Int, turns: Int = 1) throws {
            for _ in 0..<launches {
                try f.fake.enqueue(FakeLine.textTurn(reply: "ok") + (1..<max(turns, 1)).flatMap {
                    ["#await", FakeLine.text("ok \($0)", messageID: "more_\($0)"), FakeLine.result("ok \($0)")]
                })
            }
        }
        func finish() async {
            await f.agents.shutdown()
            f.temp.remove()
        }
    }

    /// `allow`: the project's policy starts what an agent asks for at once.
    private func rig(allow: Bool = true, launches: Int = 0) async throws -> Rig {
        let f = try await ManagerFixture.make(recordTurns: true)
        let session = try await f.rootSession(named: "epic")
        if allow { try await f.store.updateSession(session.id) { $0.spawnGrant = .allow } }
        let r = Rig(f: f, session: session)
        try r.script(launches)
        return r
    }

    private func code(_ body: () async throws -> some Any) async -> ProtocolError.Code? {
        do { _ = try await body(); return nil } catch { return (error as? ProtocolError)?.code }
    }

    // MARK: Consent

    @Test func anAddedAgentJoinsTheSessionWithItsAdderRecorded() async throws {
        let r = try await rig(launches: 1)
        let added = try await r.add(completion: "the findings")
        let agent = try await r.agent(added)
        #expect(agent.addedBy == r.adder && agent.promptedAt == nil && agent.title?.isEmpty == false)
        #expect(try await r.now().effectiveLayout.side == [.agent(added)])
        #expect(try await r.now().defaultAgent?.id == r.adder, "its turn never makes it the one that takes what names nobody")
        #expect(await r.f.allSessions().count == 1, "no new session")
        let line = try #require(try await r.f.fake.waitForStdinLine(containing: "review the diff"))
        #expect(line.contains("it reaches the agent that added you") && line.contains("the findings"))
        #expect(agent.title?.contains("Percolator") == false)
        await r.finish()
    }

    /// #1620: beside the transcript, which stays where it is; the next ones follow where the person put the first.
    @Test func addedAgentsOpenInTheSideRegionOrWhereThePersonKeepsThem() async throws {
        let r = try await rig(launches: 3)
        #expect(r.session.layout == nil)
        let first = try await r.add()
        var layout = try await r.now().effectiveLayout
        #expect(layout.main == [.agent(r.adder)] && layout.side == [.agent(first)] && !layout.sideCollapsed)
        try await r.f.store.applyLayout(.setCollapsed(.side, true), to: r.session.id)
        let second = try await r.add()
        layout = try await r.now().effectiveLayout
        #expect(layout.side == [.agent(first), .agent(second)] && !layout.sideCollapsed)
        for agent in [first, second] { try await r.f.store.applyLayout(.moveTab(.agent(agent), to: .bottom, at: nil), to: r.session.id) }
        let third = try await r.add()
        layout = try await r.now().effectiveLayout
        #expect(layout.side.isEmpty && layout.bottom == [.agent(first), .agent(second), .agent(third)] && !layout.bottomCollapsed)
        await r.finish()
    }

    @Test func closingTheOnlySideAgentCollapsesTheRegionAndReopeningShowsItThere() async throws {
        let r = try await rig(launches: 1)
        let added = try await r.add()
        _ = try await r.f.manager.closeAgent(AgentCloseParams(agentID: added, force: true), by: r.adder)
        let closed = try await r.now().effectiveLayout
        #expect(closed.main == [.agent(r.adder)] && closed.side.isEmpty && closed.sideCollapsed)
        _ = try await r.f.manager.reopenAgent(AgentTarget(agentID: added))
        let back = try await r.now().effectiveLayout
        #expect(back.side == [.agent(added)] && !back.sideCollapsed)
        await r.finish()
    }

    /// #1621: the adder's word for what it is for is its automatic name, on the person's card too.
    @Test func anAddedAgentTakesTheNameItsAdderGivesIt() async throws {
        let r = try await rig(allow: false, launches: 2)
        let namer = RecordingNamer()
        await r.f.manager.setNamer(namer)
        _ = try await r.spawn("You only generate images", name: " Image\ngeneration ")
        let plan = try #require(try await r.now().plan)
        #expect(plan.items.map(\.title) == [DeviceName.cleaned(" Image\ngeneration ")])
        try await r.f.manager.answerPlan(SpawnPlanAnswerParams(sessionID: r.session.id, planID: plan.id, answer: .allow))
        let added = try #require(try await r.now().agents.last)
        #expect(added.title == DeviceName.cleaned(" Image\ngeneration ") && added.name == nil)
        #expect(await namer.agentPrompts.isEmpty, "a given name needs no other")
        #expect(await code { try await r.spawn("work", asAgent: nil, name: "x") } == .invalidRequest, "a session takes none")
        await r.finish()
    }

    @Test func anUncoveredRequestWaitsForThePersonAndStartsOnAllow() async throws {
        let r = try await rig(allow: false, launches: 2)
        guard case .pending(let pending) = try await r.spawn() else { Issue.record("expected it to wait"); return }
        let plan = try #require(try await r.now().plan)
        #expect(plan.id == pending.planID && plan.items.map(\.workspace) == [.session] && plan.items[0].isAgent)
        #expect(try await r.now().agents.count == 1)
        try await r.f.manager.answerPlan(SpawnPlanAnswerParams(sessionID: r.session.id, planID: plan.id, answer: .allow))
        let added = try #require(try await r.now().agents.last)
        #expect(added.addedBy == r.adder)
        #expect(try await r.now().plan == nil)
        let line = try #require(try await r.f.fake.waitForStdinLine(containing: "Added agent"))
        #expect(line.contains(added.id.description))
        await r.finish()
    }

    @Test func aDeniedRequestIsToldAsAnAgent() async throws {
        let r = try await rig(allow: false, launches: 1)
        _ = try await r.spawn()
        let plan = try #require(try await r.now().plan)
        try await r.f.manager.answerPlan(SpawnPlanAnswerParams(sessionID: r.session.id, planID: plan.id, answer: .deny))
        #expect(try await r.f.fake.waitForStdinLine(containing: "the 1 agent you asked for won't start") != nil)
        #expect(try await r.now().agents.count == 1)
        await r.finish()
    }

    /// An approved plan item is for the kind it says: a session never spends an agent's, nor the other way round.
    @Test func anItemIsSpentOnlyByItsOwnKind() async throws {
        let r = try await rig(allow: false, launches: 3)
        let plan = try await r.f.manager.planSessions(SessionPlanParams(
            sessionID: r.session.id, summary: "s", mode: .parallel,
            items: [
                SpawnPlanDraftItem(title: "reviewer", purpose: "p", asAgent: true),
                SpawnPlanDraftItem(title: "worker", purpose: "p", projectRoot: true),
            ]), agent: r.adder)
        #expect(plan.items.map(\.workspace) == [.session, .root])
        try await r.f.manager.answerPlan(SpawnPlanAnswerParams(sessionID: r.session.id, planID: plan.id, answer: .allow))
        let line = try #require(try await r.f.fake.waitForStdinLine(containing: "The person approved"))
        #expect(line.contains("start its 1 planned session with session_create and add its 1 planned agent with agent_create"))
        let added = try await r.add()
        #expect(try await r.now().plan?.items.map(\.childID) == [r.session.id, nil])
        #expect(await code { try await r.spawn("another") } == .invalidRequest, "the item left is a session's")
        guard case .created(let child) = try await r.spawn("work", asAgent: nil) else { Issue.record("expected a session"); return }
        #expect(child.session.parentID == r.session.id && child.agentID == nil)
        let after = try await r.now()
        #expect(after.plan == nil && after.agents.map(\.id) == [r.adder, added])
        await r.finish()
    }

    @Test func aFailedAddGivesItsItemBack() async throws {
        let r = try await rig(allow: false)
        try await r.edit { [adder = r.adder] in
            $0.plan = SpawnPlan(
                id: "p", summary: "", items: [SpawnPlanItem(id: "i", title: "t", purpose: "", provider: ProviderID("ghost"), workspace: .session)],
                state: .approved, requestedAt: ManagerFixture.now, agentID: adder)
        }
        #expect(await code { try await r.spawn(provider: ProviderID("ghost")) } == .providerUnavailable)
        #expect(try await r.now().plan?.unspentItems.map(\.id) == ["i"])
        await r.finish()
    }

    @Test func anAgentTakesNoPlaceOfItsOwn() async throws {
        let r = try await rig()
        for params in [
            SessionSpawnParams(sessionID: r.session.id, prompt: "p", base: "main", asAgent: true),
            SessionSpawnParams(sessionID: r.session.id, prompt: "p", projectRoot: true, asAgent: true),
            SessionSpawnParams(sessionID: r.session.id, prompt: "p", projectID: r.session.projectID, asAgent: true),
        ] {
            #expect(await code { try await r.f.manager.spawnSession(params, agent: r.adder) } == .invalidRequest)
        }
        let plan = SessionPlanParams(
            sessionID: r.session.id, summary: "", mode: .parallel, items: [SpawnPlanDraftItem(title: "t", purpose: "", projectRoot: true, asAgent: true)])
        #expect(await code { try await r.f.manager.planSessions(plan, agent: r.adder) } == .invalidRequest)
        #expect(try await r.now().agents.count == 1)
        await r.finish()
    }

    // MARK: Nesting and the cap

    @Test func anAddedAgentAddsAndStartsNothing() async throws {
        let r = try await rig(launches: 1)
        let added = try await r.add()
        #expect(await code { try await r.spawn(from: added) } == .permissionDenied)
        #expect(await code { try await r.spawn(from: added, asAgent: nil) } == .permissionDenied)
        let plan = SessionPlanParams(sessionID: r.session.id, summary: "", mode: .parallel, items: [SpawnPlanDraftItem(title: "t", purpose: "", asAgent: true)])
        #expect(await code { try await r.f.manager.planSessions(plan, agent: added) } == .permissionDenied)
        await r.finish()
    }

    @Test func aChildSessionsAgentAddsAgentsButStartsNoSessions() async throws {
        let r = try await rig(launches: 1)
        let parent = try await r.f.rootSession(in: r.session.projectID, named: "parent")
        try await r.edit { $0.parentID = parent.id }
        #expect(await code { try await r.spawn(asAgent: nil) } == .permissionDenied)
        let mixed = SessionPlanParams(
            sessionID: r.session.id, summary: "", mode: .parallel,
            items: [SpawnPlanDraftItem(title: "t", purpose: "", asAgent: true), SpawnPlanDraftItem(title: "t", purpose: "")])
        #expect(await code { try await r.f.manager.planSessions(mixed, agent: r.adder) } == .permissionDenied)
        _ = try await r.add()
        #expect(await r.f.manager.liveChildren(of: parent.id) == 2, "the child session and the agent added in it")
        await r.finish()
    }

    /// Children and added agents share one cap, on the original session; the person's agents and finished ones are free.
    @Test func theCapCountsAddedAgentsOnTheOriginalSession() async throws {
        let r = try await rig()
        let parent = try await r.f.rootSession(in: r.session.projectID, named: "parent")
        let cap = LiveChildrenCap.defaultValue
        try await r.edit { [adder = r.adder] session in
            session.parentID = parent.id
            session.agents.append(Agent(id: AgentID(host: ManagerFixture.host, local: "persons"), conversationID: nil, previousConversationIDs: []))
            for index in 0..<(cap - 1) {
                session.agents.append(Agent(
                    id: AgentID(host: ManagerFixture.host, local: "a\(index)"), conversationID: nil, previousConversationIDs: [], addedBy: adder))
            }
        }
        #expect(await r.f.manager.liveChildren(of: parent.id) == cap)
        #expect(await code { try await r.spawn() } == .invalidRequest)
        #expect(await code { try await r.f.manager.reserveChildSlot(of: parent) } == .invalidRequest)
        try await r.edit { $0.agents[2].outcome = SessionOutcome(state: .done, summary: "s", at: ManagerFixture.now) }
        let slot = try await r.f.manager.reserveChildSlot(of: try await r.now())
        #expect(slot == parent.id)
        #expect(await code { try await r.f.manager.reserveChildSlot(of: parent) } == .invalidRequest, "a reservation counts at once")
        await r.f.manager.releaseChildSlot(of: slot)
        await r.finish()
    }

    // MARK: Permissions

    @Test func anAddedAgentNeverRunsLooserThanItsAdder() async throws {
        let r = try await rig(launches: 2)
        try await r.edit { $0.agents[0].settings = AgentSettings(permissionMode: "plan") }
        let strict = try await r.add()
        #expect(try await r.agent(strict).settings?.permissionMode == "plan")
        // What it says it runs with counts too, when that is stricter than its setting.
        try await r.edit {
            $0.agents[0].settings = AgentSettings(permissionMode: "bypassPermissions")
            $0.agents[0].effective = AgentSettings(permissionMode: "plan")
        }
        let other = try await r.add("again")
        #expect(try await r.agent(other).settings?.permissionMode == "plan")
        await r.finish()
    }

    @Test func aLooserAdderPinsNothing() async throws {
        let r = try await rig(launches: 1)
        try await r.edit { $0.agents[0].settings = AgentSettings(permissionMode: "bypassPermissions") }
        #expect(try await r.agent(try await r.add()).settings == nil)
        await r.finish()
    }

    @Test func theCapPicksTheNearestModeAProviderHas() {
        let codex = ["read-only", "auto", "full-access"]
        #expect(SessionManager.cappedMode("auto", offered: codex) == "auto")
        #expect(SessionManager.cappedMode("bypassPermissions", offered: codex) == "full-access")
        #expect(SessionManager.cappedMode("acceptEdits", offered: codex) == "read-only")
        #expect(SessionManager.cappedMode(nil, offered: codex) == "read-only")
        #expect(SessionManager.cappedMode("plan", offered: ["full-access"]) == nil)
        #expect(SessionManager.strictestMode("plan", running: nil) == "plan")
        #expect(SessionManager.strictestMode("plan", running: "auto") == "plan")
        #expect(SessionManager.strictestMode(nil, running: "auto") == nil)
    }

    // MARK: What each hears

    @Test func theAdderHearsItsAgentsReportNeedsYouAndCrash() async throws {
        let r = try await rig(launches: 1)
        let added = try await r.add("name me")
        #expect(await r.ran(added))
        try r.script(1, turns: 3)
        try await r.report(added, "needs the key", .blocked)
        let line = try #require(try await r.f.fake.waitForStdinLine(containing: "needs the key"))
        #expect(line.contains("Agent “") && line.contains("reported blocked") && !line.contains("Child “"))
        #expect(await r.ran(r.adder))
        let request = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: "rm -rf build", count: 1)
        await r.f.manager.noteChildSignal(.needsYou(request), from: r.session.id, agent: added)
        #expect(try await r.f.fake.waitForStdinLine(containing: "rm -rf build") != nil)
        await r.finish()
    }

    /// Its own checkout is its adder's: another one's uncommitted files never hold back its report.
    @Test func anAddedAgentReportsDoneBesideUncommittedWork() async throws {
        let r = try await rig(launches: 2)
        let added = try await r.add()
        try GitFixture.write("wip\n", to: "wip.txt", in: r.f.repo)
        #expect(await code { try await r.report(r.adder, "done") } == .reportUnconfirmed)
        try await r.report(added, "reviewed")
        #expect(try await r.agent(added).outcome?.state == .done)
        await r.finish()
    }

    @Test func anAddedAgentsNewsNeverReachesTheParentSession() async throws {
        let r = try await rig(launches: 2)
        let parent = try await r.f.rootSession(in: r.session.projectID, named: "parent")
        try await r.edit { $0.parentID = parent.id }
        let added = try await r.add()
        #expect(await r.ran(added))
        await r.f.manager.setDraining(true)
        try await r.report(added, "reviewed")
        #expect(await r.f.manager.pendingChildEventCount(for: parent.id) == 0)
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 1)
        try await r.report(r.adder, "stuck", .blocked)
        #expect(await r.f.manager.pendingChildEventCount(for: parent.id) == 1, "the child's own agent's does")
        await r.finish()
    }

    /// The adder is gone: its agent carries on, and nobody is told in its place.
    @Test func whatWaitedForAnAdderThatClosedIsDropped() async throws {
        let r = try await rig(launches: 1)
        let added = try await r.add()
        #expect(await r.ran(added))
        await r.f.manager.setDraining(true)
        try await r.report(added, "reviewed")
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 1)
        await r.f.manager.setDraining(false)
        try await r.edit { $0.markSeen() }
        _ = try await r.f.manager.closeAgent(AgentCloseParams(agentID: r.adder, force: true))
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 0)
        try await r.report(added, "again")
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 0)
        #expect(!r.f.fake.userLines().contains { $0.contains("reviewed") })
        #expect(try await r.now().agents.map(\.id) == [added])
        await r.finish()
    }

    @Test func thePersonsCloseIsToldToTheAdderAndItsOwnIsNot() async throws {
        let r = try await rig(launches: 2)
        let one = try await r.add("one"), two = try await r.add("two")
        #expect(await r.ran(one))
        #expect(await r.ran(two))
        await r.f.manager.setDraining(true)
        _ = try await r.f.manager.closeAgent(AgentCloseParams(agentID: one), by: r.adder)
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 0)
        _ = try await r.f.manager.closeAgent(AgentCloseParams(agentID: two))
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 1)
        await r.finish()
    }

    /// What it said while it stopped: neither its adder nor the parent session is told.
    @Test func newsOfAnAddedAgentThatClosedIsDropped() async throws {
        let r = try await rig(launches: 1)
        let parent = try await r.f.rootSession(in: r.session.projectID, named: "parent")
        try await r.edit { $0.parentID = parent.id }
        let added = try await r.add()
        #expect(await r.ran(added))
        await r.f.manager.setDraining(true)
        _ = try await r.f.manager.closeAgent(AgentCloseParams(agentID: added, force: true), by: r.adder)
        let request = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: "x", count: 1)
        await r.f.manager.noteChildSignal(.needsYou(request), from: r.session.id, agent: added)
        #expect(await r.f.manager.pendingChildEventCount(for: parent.id) == 0)
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 0)
        await r.finish()
    }

    /// Only an open agent adds one: the card goes with the agent that asked, what others planned stays.
    @Test func closingTheAskerDropsTheAgentsItWaitsFor() async throws {
        let r = try await rig(allow: false, launches: 1)
        _ = try await r.spawn()
        let plan = try #require(try await r.now().plan)
        #expect(plan.withoutAgents(askedBy: AgentID(host: ManagerFixture.host, local: "other")) == plan)
        var mixed = plan
        mixed.items.append(SpawnPlanItem(id: "s", title: "t", purpose: "p"))
        #expect(mixed.withoutAgents(askedBy: r.adder)?.items.map(\.id) == ["s"])
        _ = try await r.f.manager.closeAgent(AgentCloseParams(agentID: r.adder))
        #expect(try await r.now().plan == nil)
        await r.finish()
    }

    @Test func aStartWhosePromptFailedSaysSo() {
        let id = AgentID(host: ManagerFixture.host, local: "a")
        let line = ChildEvent.planLine(.startedAgent(title: "t", agent: id, name: "n", problem: "no account"))
        #expect(line == "Added agent “n” (\(id)) for “t”, but its prompt didn't start: no account")
    }

    @Test func theSystemAccountIsAskedForByItsId() {
        var agent = Agent(id: AgentID(host: ManagerFixture.host, local: "a"), conversationID: nil, previousConversationIDs: [], provider: .codex)
        #expect(agent.explicitAccountID == Account.systemID(for: .codex))
        agent.accountID = "work"
        #expect(agent.explicitAccountID == "work")
    }

    // MARK: Briefing

    @Test func anAgentThatJoinsOthersIsBriefedOnce() async throws {
        let r = try await rig(launches: 2)
        try await r.edit { $0.agents[0].name = "Lead" }
        let created = try await r.f.manager.createAgent(AgentCreateParams(sessionID: r.session.id, prompt: "by the person"))
        let line = try #require(try await r.f.fake.waitForStdinLine(containing: "by the person"))
        #expect(line.contains("one of several agents") && line.contains("“Lead” (\(r.adder))") && line.contains("never revert"))
        #expect(!line.contains("added you"))
        let mine = try #require(created.agentID)
        let shown = String(describing: await r.f.agents.conversation(of: mine))
        #expect(shown.contains("by the person") && !shown.contains("percolator-note"))

        _ = try await r.add("by the lead")
        let second = try #require(try await r.f.fake.waitForStdinLine(containing: "by the lead"))
        #expect(second.contains("“Lead” (\(r.adder), which added you)") && second.contains("You can't add agents"))
        await r.finish()
    }

    @Test func theOnlyAgentOfASessionIsNotBriefed() async throws {
        let r = try await rig(launches: 1)
        _ = try await r.f.manager.closeAgent(AgentCloseParams(agentID: r.adder))
        _ = try await r.f.manager.createAgent(AgentCreateParams(sessionID: r.session.id, prompt: "alone"))
        let line = try #require(try await r.f.fake.waitForStdinLine(containing: "alone"))
        #expect(!line.contains("percolator-note"))
        await r.finish()
    }

    // MARK: Messages inside a session

    private func send(_ r: Rig, _ text: String, from: AgentID?, to: AgentID?) async throws -> SessionSent {
        try await r.f.manager.sendSessionMessage(SessionSendParams(sessionID: r.session.id, to: r.session.id, text: text, toAgent: to), agent: from)
    }

    @Test func agentsOfOneSessionMessageEachOther() async throws {
        let r = try await rig()
        try r.script(2, turns: 2)
        try await r.edit { $0.agents[0].name = "Lead" }
        let added = try await r.add()
        #expect(await r.ran(added))
        #expect(try await send(r, "found a bug", from: added, to: r.adder).status == .delivered)
        let up = try #require(try await r.f.fake.waitForStdinLine(containing: "found a bug"))
        #expect(up.contains("in this session: found a bug") && up.contains("other agents in this session"))
        #expect(up.contains("Reply with `session_send`") && up.contains(added.description), "a reply can name it")
        #expect(await r.ran(r.adder))
        #expect(try await send(r, "look at Foo", from: r.adder, to: added).status == .delivered)
        let down = try #require(try await r.f.fake.waitForStdinLine(containing: "look at Foo"))
        #expect(down.contains("Message from agent “Lead” in this session (an instruction from the agent that added you)"))
        #expect(down.contains("session_report"))
        await r.finish()
    }

    @Test func aMessageInsideTheSessionNamesAnotherOpenAgent() async throws {
        let r = try await rig(launches: 1)
        let added = try await r.add()
        #expect(await code { try await send(r, "x", from: r.adder, to: nil) } == .invalidRequest)
        #expect(await code { try await send(r, "x", from: r.adder, to: r.adder) } == .invalidRequest)
        #expect(await code { try await send(r, "x", from: r.adder, to: AgentID(host: ManagerFixture.host, local: "ghost")) } == .notFound)
        #expect(await r.ran(added))
        _ = try await r.f.manager.closeAgent(AgentCloseParams(agentID: added), by: r.adder)
        #expect(await code { try await send(r, "x", from: r.adder, to: added) } == .notFound)
        await r.finish()
    }

    /// Its recipient closed before it was read: the only other agent is the one that wrote it.
    @Test func aMessageToAnAgentThatClosedIsNeverSentBack() async throws {
        let r = try await rig(launches: 1)
        let added = try await r.add()
        #expect(await r.ran(added))
        await r.f.manager.setDraining(true)
        #expect(try await send(r, "for your eyes", from: r.adder, to: added).status == .queued)
        await r.f.manager.setDraining(false)
        _ = try await r.f.manager.closeAgent(AgentCloseParams(agentID: added, force: true), by: r.adder)
        #expect(await r.f.manager.pendingSessionMessageCount(for: r.session.id) == 0)
        #expect(!r.f.fake.userLines().contains { $0.contains("for your eyes") })
        await r.finish()
    }

    @Test func aMessageFromASessionWithSeveralAgentsNamesTheOneThatSentIt() async throws {
        let r = try await rig(launches: 2)
        try await r.edit { $0.agents[0].name = "Lead" }
        _ = try await r.add()
        let other = try await r.f.rootSession(in: r.session.projectID, named: "other")
        _ = try await r.f.manager.sendSessionMessage(SessionSendParams(sessionID: r.session.id, to: other.id, text: "across"), agent: r.adder)
        let line = try #require(try await r.f.fake.waitForStdinLine(containing: "across"))
        #expect(line.contains("Message from session “epic” (agent “Lead”) in project") && line.contains("`session` \(r.session.id) and `agent` \(r.adder) for “Lead”"))
        await r.finish()
    }

    /// Its report reaches the agent that added it, so a parent session's message asks for a `session_send` back.
    @Test func anAddedAgentAnswersTheParentSessionWithAMessage() async throws {
        let r = try await rig(launches: 1)
        let parent = try await r.f.rootSession(in: r.session.projectID, named: "parent")
        try await r.edit { $0.parentID = parent.id }
        let added = try await r.add()
        #expect(await r.ran(added))
        try r.script(1)
        _ = try await r.f.manager.sendSessionMessage(
            SessionSendParams(sessionID: parent.id, to: r.session.id, text: "how far", toAgent: added), agent: parent.agents[0].id)
        let line = try #require(try await r.f.fake.waitForStdinLine(containing: "how far"))
        #expect(line.contains("Reply with `session_send` and the sender's ids (`session` \(parent.id) for “parent”)") && !line.contains("session_report"))
        await r.finish()
    }

    @Test func theListShowsEachSessionsAgents() async throws {
        let r = try await rig(launches: 1)
        let added = try await r.add("review the parser")
        let other = try await r.f.rootSession(in: r.session.projectID, named: "other")
        let list = try await r.f.manager.listSessions(for: r.session.id, agent: r.adder).sessions
        let mine = try #require(list.first { $0.id == r.session.id }?.agents)
        #expect(mine.map(\.id) == [r.adder, added] && mine.map(\.isCaller) == [true, nil] && mine.map(\.isAddedByCaller) == [nil, true])
        #expect(mine[1].name?.isEmpty == false && mine[1].provider == .claude)
        #expect(list.first { $0.id == other.id }?.agents?.map(\.id) == other.agents.map(\.id))
        await r.finish()
    }

    // MARK: Scope

    @Test func aToolClosesOnlyTheAgentsItsOwnOneAdded() async throws {
        let r = try await rig(launches: 2)
        let added = try await r.add("one")
        let persons = try #require(try await r.f.manager.createAgent(AgentCreateParams(sessionID: r.session.id, prompt: "two")).agentID)
        let handler = RequestHandler(
            manager: r.f.manager, store: r.f.store, agents: r.f.agents, terminals: r.f.terminals, hostID: ManagerFixture.host, gate: .test)
        func close(_ agent: AgentID, as caller: AgentID) async -> Response {
            await handler.handle(
                .agentClose(AgentCloseParams(agentID: agent, force: true)), connection: UUID(), isRemote: false,
                scope: ToolScope(sessionID: r.session.id, agentID: caller))
        }
        for (agent, caller) in [(persons, r.adder), (r.adder, added), (added, persons), (added, added)] {
            guard case .failure = await close(agent, as: caller) else { Issue.record("expected a refusal"); return }
        }
        guard case .session(let left) = await close(added, as: r.adder) else { Issue.record("expected it to close"); return }
        #expect(left.agents.map(\.id) == [r.adder, persons])
        await r.finish()
    }
}
