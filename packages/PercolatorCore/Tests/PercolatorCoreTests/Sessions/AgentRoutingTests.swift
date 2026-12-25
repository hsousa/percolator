import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Which agent of a session takes what is sent to it (#1454, ADR 0056): the one named, a child's events the agent that
/// started the child, anything else the agent the person last prompted, else the most recently active.
@Suite(.timeLimit(.minutes(1))) struct AgentRoutingTests {
    private static let second = AgentID(host: ManagerFixture.host, local: "second")

    private struct Rig: Sendable {
        let f: ManagerFixture
        /// Holds two agents, neither prompted yet.
        let session: Session
        let other: Session
        var first: AgentID { session.agents[0].id }

        func now() async throws -> Session { try #require(await f.store.session(session.id)) }
        func agent(_ id: AgentID) async throws -> Agent { try #require(try await now().agents.first { $0.id == id }) }
        func edit(_ change: @escaping @Sendable (inout Session) -> Void) async throws { try await f.store.updateSession(session.id, change) }
        func send(_ text: String, toAgent: AgentID? = nil) async throws -> SessionSent {
            try await f.manager.sendSessionMessage(SessionSendParams(sessionID: other.id, to: session.id, text: text, toAgent: toAgent))
        }
        /// `other` becomes a child of the session that `starter` started.
        func adopt(startedBy starter: AgentID?) async throws {
            try await f.store.updateSession(other.id) {
                $0.parentID = session.id
                $0.parentAgentID = starter
            }
        }
        func report(_ summary: String) async throws {
            _ = try await f.manager.reportSession(SessionReportParams(sessionID: other.id, state: .done, summary: summary))
        }
        /// `agent`'s turn ran to its end.
        func ran(_ agent: AgentID) async -> Bool {
            await TerminalProbe.eventually { await f.store.session(session.id)?.agents.first { $0.id == agent }?.unread == true }
        }
        func finish() async {
            await f.agents.shutdown()
            f.temp.remove()
        }
    }

    private func rig(turns: Int = 1) async throws -> Rig {
        let f = try await ManagerFixture.make()
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.rootSession(in: project.id, named: "epic")
        let other = try await f.rootSession(in: project.id, named: "fix-a")
        try await f.store.updateSession(session.id) {
            $0.agents.append(Agent(id: Self.second, conversationID: nil, previousConversationIDs: []))
        }
        for _ in 0..<turns { try f.fake.enqueue(FakeLine.textTurn(reply: "ok")) }
        return Rig(f: f, session: session, other: other)
    }

    /// A first turn that stays open until `go` is touched, then one more turn.
    private static let busyThenIdle = [
        "#await", FakeLine.initialize(), FakeLine.text("working", messageID: "msg_1"), "#touch busy", "#waitfile go", FakeLine.result("working"),
        "#await", FakeLine.text("ok 2", messageID: "msg_2"), FakeLine.result("ok 2"),
    ]

    private func code(_ body: () async throws -> some Any) async -> ProtocolError.Code? {
        do { _ = try await body(); return nil } catch { return (error as? ProtocolError)?.code }
    }

    // MARK: The default agent

    @Test func theAgentThePersonLastPromptedTakesAMessage() async throws {
        let r = try await rig(turns: 0)
        try r.f.fake.enqueue(FakeLine.textTurn(reply: "ok") + ["#await", FakeLine.text("ok 2", messageID: "msg_2"), FakeLine.result("ok 2")])
        try await r.f.manager.prompt(AgentPromptParams(agentID: Self.second, text: "hi"))
        #expect(try await r.agent(Self.second).promptedAt != nil)
        #expect(await r.ran(Self.second))
        #expect(try await r.agent(Self.second).activeAt != nil)
        try await r.edit { $0.markSeen() }
        #expect(try await r.send("the flake is in Foo").status == .delivered)
        #expect(await r.ran(Self.second))
        #expect(try await r.agent(r.first).activeAt == nil, "the other agent heard nothing")
        await r.finish()
    }

    /// A message starts a turn, but it isn't the person's prompt: it never changes where the next one goes.
    @Test func aMessageNeverMakesItsRecipientTheDefault() async throws {
        let r = try await rig()
        try await r.edit { $0.agents[0].promptedAt = Date(timeIntervalSince1970: 1) }
        _ = try await r.send("look", toAgent: Self.second)
        #expect(await r.ran(Self.second))
        #expect(try await r.agent(Self.second).promptedAt == nil)
        #expect(try await r.now().defaultAgent?.id == r.first)
        await r.finish()
    }

    @Test func aChildsFirstPromptIsNotThePersons() async throws {
        let r = try await rig()
        try await r.edit { $0.spawnGrant = .allow }
        let outcome = try await r.f.manager.spawnSession(
            SessionSpawnParams(sessionID: r.session.id, prompt: "fix it", projectRoot: true), agent: Self.second)
        guard case .created(let created) = outcome else { Issue.record("expected a child, got \(outcome)"); return }
        #expect(created.promptError == nil)
        #expect(created.session.agents[0].promptedAt == nil)
        #expect(created.session.parentID == r.session.id && created.session.parentAgentID == Self.second)
        await r.finish()
    }

    /// A compaction at the threshold and a resume after a limit are the daemon's prompts, not the person's.
    @Test func theDaemonsOwnPromptsNeverMakeTheirAgentTheDefault() async throws {
        let r = try await rig(turns: 0)
        let json = #"""
        {"claude": {"binaryPath": "\#(r.f.fake.executable.path)"}, "agent": {"autoResumeOnLimit": true},
         "env": {"FAKE_CLAUDE_DIR": "\#(r.f.fake.directory.path)", "CLAUDE_CONFIG_DIR": "\#(r.f.claudeHome.path)"}}
        """#
        try json.write(to: r.f.paths.configFile, atomically: true, encoding: .utf8)
        try r.f.fake.enqueue(["#await", FakeLine.initialize(), "#hang"])
        try r.f.fake.enqueue(["#await", FakeLine.initialize(), "#hang"])
        #expect(try await r.f.manager.compactAgent(AgentCompactParams(agentID: Self.second), automatic: true).queued)
        #expect(try await r.agent(Self.second).promptedAt == nil)
        await r.f.manager.resumeAfterLimit(r.first, session: r.session.id)
        #expect(await r.f.agents.isInTurn(r.first), "resumed")
        #expect(try await r.agent(r.first).promptedAt == nil)
        await r.finish()
    }

    // MARK: Named recipients

    @Test func aMessageGoesToTheAgentItNames() async throws {
        let r = try await rig()
        try await r.edit { $0.agents[0].promptedAt = Date(timeIntervalSince1970: 1) }
        #expect(try await r.send("for you", toAgent: Self.second).status == .delivered)
        #expect(await r.ran(Self.second))
        #expect(try await r.agent(r.first).activeAt == nil)
        await r.finish()
    }

    @Test func aMessageToAnAgentTheSessionDoesNotHaveIsRefused() async throws {
        let r = try await rig()
        #expect(await code { try await r.send("x", toAgent: AgentID(host: ManagerFixture.host, local: "ghost")) } == .notFound)
        #expect(await code { try await r.send("x", toAgent: r.other.agents[0].id) } == .notFound)
        #expect(await r.f.manager.pendingSessionMessageCount(for: r.session.id) == 0)
        await r.finish()
    }

    /// Two agents each with a message waiting get their own turns; neither's words reach the other.
    @Test func eachAgentGetsOnlyItsOwnMessages() async throws {
        let r = try await rig(turns: 2)
        await r.f.manager.setDraining(true)
        #expect(try await r.send("alpha", toAgent: r.first).status == .queued)
        #expect(try await r.send("beta", toAgent: Self.second).status == .queued)
        await r.f.manager.setDraining(false)
        await r.f.manager.deliverAllSessionMessages()
        #expect(await r.ran(r.first))
        #expect(await r.ran(Self.second))
        let lines = r.f.fake.userLines()
        #expect(lines.count { $0.contains("alpha") } == 1 && lines.count { $0.contains("beta") } == 1)
        #expect(!lines.contains { $0.contains("alpha") && $0.contains("beta") })
        await r.finish()
    }

    /// The limit on waiting messages is each agent's: one agent's full queue never refuses another's message.
    @Test func aFullQueueRefusesOnlyItsOwnAgentsMessages() async throws {
        let r = try await rig(turns: 0)
        try r.f.fake.enqueue(Self.busyThenIdle)
        try r.f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        try await r.f.manager.prompt(AgentPromptParams(agentID: Self.second, text: "start"))
        #expect(await r.f.fake.reached("busy"))
        for index in 1...SessionManager.maxPendingMessages { #expect(try await r.send("n\(index)", toAgent: Self.second).status == .queued) }
        #expect(await code { try await r.send("too many", toAgent: Self.second) } == .sessionBusy)
        #expect(try await r.send("for the idle one", toAgent: r.first).status == .delivered)
        #expect(await r.ran(r.first))
        await r.finish()
    }

    // MARK: Child events

    @Test func aChildsReportGoesToTheAgentThatStartedIt() async throws {
        let r = try await rig()
        try await r.edit { $0.agents[0].promptedAt = Date(timeIntervalSince1970: 1) }
        try await r.adopt(startedBy: Self.second)
        try await r.report("fixed the flake")
        #expect(await r.ran(Self.second))
        #expect(try await r.agent(r.first).activeAt == nil)
        await r.finish()
    }

    @Test func aStarterThatClosedLeavesTheChildToTheDefaultAgent() async throws {
        let r = try await rig()
        try await r.adopt(startedBy: Self.second)
        _ = try await r.f.manager.closeAgent(AgentCloseParams(agentID: Self.second))
        try await r.report("fixed the flake")
        #expect(await r.ran(r.first))
        await r.finish()
    }

    /// The starter runs a turn: another agent's turn ending meanwhile must not deliver to it, nor take its event.
    @Test func anEventWaitsForItsOwnAgentsTurnToEnd() async throws {
        let r = try await rig(turns: 0)
        try r.f.fake.enqueue(Self.busyThenIdle)
        try r.f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        try await r.adopt(startedBy: Self.second)
        try await r.f.manager.prompt(AgentPromptParams(agentID: Self.second, text: "start"))
        #expect(await r.f.fake.reached("busy"))
        try await r.report("fixed the flake")
        try await r.f.manager.prompt(AgentPromptParams(agentID: r.first, text: "meanwhile"))
        #expect(await r.ran(r.first))
        await r.f.manager.turnSettled(r.first, session: r.session.id, succeeded: true)
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 1)
        try r.f.fake.touch("go")
        #expect(try await r.f.fake.waitForStdinLine(containing: "fixed the flake") != nil)
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 0)
        await r.finish()
    }

    @Test func closingAnAgentHandsWhatWaitsForItToAnother() async throws {
        let r = try await rig(turns: 0)
        try r.f.fake.enqueue(["#await", FakeLine.initialize(), "#touch busy", "#hang"])
        try r.f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        try await r.adopt(startedBy: Self.second)
        try await r.f.manager.prompt(AgentPromptParams(agentID: Self.second, text: "start"))
        #expect(await r.f.fake.reached("busy"))
        try await r.report("fixed the flake")
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 1)
        _ = try await r.f.manager.closeAgent(AgentCloseParams(agentID: Self.second, force: true))
        #expect(await r.ran(r.first))
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 0)
        await r.finish()
    }

    @Test func aSessionWithoutAgentsRefusesAMessageAndKeepsAChildsEvent() async throws {
        let r = try await rig()
        try await r.adopt(startedBy: r.first)
        for agent in [r.first, Self.second] { _ = try await r.f.manager.closeAgent(AgentCloseParams(agentID: agent)) }
        #expect(await code { try await r.send("x") } == .invalidRequest)
        try await r.report("fixed the flake")
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 1)
        _ = try await r.f.manager.reopenAgent(AgentTarget(agentID: r.first))
        #expect(try await r.f.fake.waitForStdinLine(containing: "fixed the flake") != nil, "told once it is back")
        #expect(await r.ran(r.first))
        #expect(await r.f.manager.pendingChildEventCount(for: r.session.id) == 0)
        await r.finish()
    }

    @Test func aDetachIsToldToTheStarterAndForgetsIt() async throws {
        let r = try await rig()
        try await r.edit { $0.agents[0].promptedAt = Date(timeIntervalSince1970: 1) }
        try await r.adopt(startedBy: Self.second)
        let detached = try await r.f.manager.detachSession(r.other.id)
        #expect(detached.parentID == nil && detached.parentAgentID == nil)
        #expect(await r.ran(Self.second))
        #expect(try await r.agent(r.first).activeAt == nil)
        await r.finish()
    }

    // MARK: Spawning

    /// The child's defaults are those of the agent that asks, never another agent's of the session.
    @Test func aChildTakesTheAskingAgentsProviderAndAccount() async throws {
        let r = try await rig()
        try await r.edit {
            $0.spawnGrant = .allow
            $0.agents[1].accountID = "ghost"
        }
        let params = SessionSpawnParams(sessionID: r.session.id, prompt: "fix it", projectRoot: true)
        #expect(await code { try await r.f.manager.spawnSession(params, agent: Self.second) } == .accountUnavailable)
        #expect(await code { try await r.f.manager.spawnSession(params, agent: r.first) } == nil)
        try await r.edit {
            $0.agents[1].accountID = nil
            $0.agents[1].provider = ProviderID("ghost")
        }
        #expect(await code { try await r.f.manager.spawnSession(params, agent: Self.second) } == .providerUnavailable)
        await r.finish()
    }

    /// The person approved "the same provider as the agent that asked": another agent's isn't that.
    @Test func anItemWithoutAProviderMeansTheDeclaringAgents() async throws {
        let r = try await rig()
        try await r.edit { $0.agents[1].provider = .codex }
        let params = SessionSpawnParams(sessionID: r.session.id, prompt: "fix it", projectRoot: true)
        let item = SpawnPlanItem(id: "i", title: "t", purpose: "p", workspace: .root)
        let plan = SpawnPlan(id: "p", summary: "s", items: [item], state: .approved, requestedAt: Date(timeIntervalSince1970: 0), agentID: r.first)
        #expect(try await r.f.manager.checkedSpawn(params, agent: r.first).matches(item, in: plan))
        #expect(try await !r.f.manager.checkedSpawn(params, agent: Self.second).matches(item, in: plan))
        var claude = params
        claude.provider = .claude
        #expect(try await r.f.manager.checkedSpawn(claude, agent: Self.second).matches(item, in: plan))
        await r.finish()
    }

    private func declare(_ r: Rig, _ summary: String, by agent: AgentID) async throws -> SpawnPlan {
        try await r.f.manager.planSessions(SessionPlanParams(
            sessionID: r.session.id, summary: summary, mode: .sequential,
            items: [SpawnPlanDraftItem(title: "part", purpose: "do it", projectRoot: true)]), agent: agent)
    }

    @Test func aPlansAnswerGoesToTheAgentThatDeclaredIt() async throws {
        let r = try await rig()
        let plan = try await declare(r, "work the epic", by: Self.second)
        #expect(plan.agentID == Self.second)
        try await r.edit { $0.agents[0].promptedAt = Date(timeIntervalSince1970: 1) }
        try await r.f.manager.answerPlan(SpawnPlanAnswerParams(sessionID: r.session.id, planID: plan.id, answer: .allow))
        #expect(await r.ran(Self.second))
        #expect(try await r.agent(r.first).activeAt == nil)
        await r.finish()
    }

    @Test func aPlanThatTakesAnothersPlaceIsToldToThatAgent() async throws {
        let r = try await rig()
        _ = try await declare(r, "one", by: Self.second)
        _ = try await declare(r, "two", by: r.first)
        let line = try #require(try await r.f.fake.waitForStdinLine(containing: "Another agent in this session declared a new plan"))
        #expect(!line.contains("two"))
        #expect(await r.ran(Self.second))
        #expect(try await r.agent(r.first).activeAt == nil, "its own plan is no news to it")
        await r.finish()
    }

    /// An agent whose requested sessions all started has nothing to lose with the plan: telling it to ask again would start
    /// the same work twice.
    @Test func onlyAgentsWithSomethingWaitingHearThatAPlanIsGone() async throws {
        let r = try await rig()
        let (first, second, child) = (r.first, Self.second, r.other.id)
        func item(_ id: String, asker: AgentID? = nil, started: Bool = false) -> SpawnPlanItem {
            SpawnPlanItem(
                id: id, title: "t", purpose: "p", childID: started ? child : nil,
                request: asker == nil ? nil : SessionSpawnParams(sessionID: child, prompt: "p"), agentID: asker)
        }
        func waiting(_ state: SpawnPlanState, _ items: [SpawnPlanItem]) -> [AgentID?] {
            SpawnPlan(id: "p", summary: "s", items: items, state: state, requestedAt: Date(timeIntervalSince1970: 0), agentID: first).waitingAskers
        }
        #expect(waiting(.pending, [item("a"), item("b", asker: second)]) == [first, second])
        #expect(waiting(.approved, [item("a"), item("b", asker: second, started: true)]) == [first])
        #expect(waiting(.approved, [item("a", started: true), item("b", asker: second)]) == [second])
        await r.finish()
    }

    /// A request of one agent that joins another's pending plan: each hears its own part of the answer.
    @Test func eachAgentHearsItsPartOfADenial() async throws {
        let r = try await rig(turns: 2)
        let plan = try await declare(r, "work the epic", by: r.first)
        _ = try await r.f.manager.spawnSession(SessionSpawnParams(sessionID: r.session.id, prompt: "mine", projectRoot: true), agent: Self.second)
        #expect(try await r.now().plan?.items.last?.agentID == Self.second)
        try await r.f.manager.answerPlan(SpawnPlanAnswerParams(sessionID: r.session.id, planID: plan.id, answer: .deny))
        #expect(await r.ran(r.first))
        #expect(await r.ran(Self.second))
        let lines = r.f.fake.userLines()
        #expect(lines.contains { $0.contains("denied your plan “work the epic”") && !$0.contains("won't start") })
        #expect(lines.contains { $0.contains("denied your plan; the 1 session you asked for won't start") })
        await r.finish()
    }
}
