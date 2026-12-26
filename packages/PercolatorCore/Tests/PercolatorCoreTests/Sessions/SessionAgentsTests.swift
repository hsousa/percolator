import Foundation
import Synchronization
import Testing
import PercolatorProtocol
import PercolatorStore
@testable import PercolatorCore

/// Adding, closing, reopening and naming a session's agents (#1454, ADR 0056).
@Suite(.timeLimit(.minutes(1))) struct SessionAgentsTests {
    private static let pending = AgentID(host: ManagerFixture.host, local: "6f9619ff-8b86-d011-b42d-00c04fc964ff")
    /// A turn that never ends on its own.
    private static let working = ["#await", FakeLine.initialize(), "#hang"]

    private struct Rig: Sendable {
        let f: ManagerFixture
        let session: Session
        var first: AgentID { session.agents[0].id }

        func now() async throws -> Session { try #require(await f.store.session(session.id)) }
        func create(_ prompt: String = "Review the diff", id: AgentID? = nil, provider: ProviderID? = nil, account: AccountID? = nil,
                    settings: AgentSettings? = nil) async throws -> SessionCreated {
            try await f.manager.createAgent(AgentCreateParams(
                sessionID: session.id, agentID: id, prompt: prompt, provider: provider, accountID: account, settings: settings))
        }
        func close(_ agent: AgentID, force: Bool? = nil) async throws -> Session {
            try await f.manager.closeAgent(AgentCloseParams(agentID: agent, force: force))
        }
        func reopen(_ agent: AgentID) async throws -> Session { try await f.manager.reopenAgent(AgentTarget(agentID: agent)) }
        func eventually(_ condition: @escaping @Sendable () async -> Bool) async -> Bool { await TerminalProbe.eventually(condition) }
        func finish() async {
            await f.agents.shutdown()
            f.temp.remove()
        }
    }

    private func rig(recordConversations: Bool = false) async throws -> Rig {
        let f = try await ManagerFixture.make(recordTurns: true, recordConversations: recordConversations)
        return Rig(f: f, session: try await f.rootSession())
    }

    private func code(_ body: () async throws -> some Any) async -> ProtocolError.Code? {
        do { _ = try await body(); return nil } catch { return (error as? ProtocolError)?.code }
    }

    // MARK: Creating

    @Test func aNewAgentJoinsWithItsPromptItsTabAndItsOwnSettings() async throws {
        let r = try await rig()
        try r.f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        try await r.f.store.applyLayout(.openTab(.diff, in: .main, at: nil), to: r.session.id)
        let created = try await r.create(id: Self.pending, settings: AgentSettings(model: "opus"))
        #expect(created.promptError == nil)
        #expect(created.session.agents.map(\.id) == [r.first, Self.pending])
        #expect(created.session.agents[1].settings == AgentSettings(model: "opus"))
        #expect(created.session.agents[1].conversationID != nil, "started with its prompt")
        #expect(created.session.agents[0].conversationID == nil, "the other agent was left alone")
        #expect(created.session.effectiveLayout.main == [.agent(r.first), .diff, .agent(Self.pending)])
        #expect(await r.eventually { await r.f.store.session(r.session.id)?.agents[1].unread == true })
        #expect(try await !r.now().agents[0].unread)
        await r.finish()
    }

    @Test func refusalsLeaveNoAgentBehind() async throws {
        let r = try await rig()
        #expect(await code { try await r.create("  \n") } == .invalidRequest)
        #expect(await code { try await r.create(id: r.first) } == .invalidRequest)
        #expect(await code { try await r.create(provider: ProviderID("ghost")) } == .providerUnavailable)
        #expect(await code { try await r.create(account: "ghost") } == .accountUnavailable)
        let file = PromptAttachment(number: 1, id: try #require(AttachmentID(rawValue: String(repeating: "a", count: 64))))
        #expect(await code { try await r.f.manager.createAgent(AgentCreateParams(sessionID: r.session.id, prompt: "p", attachments: [file])) } == .invalidRequest)
        #expect(await code { try await r.f.manager.createAgent(AgentCreateParams(
            sessionID: SessionID(host: ManagerFixture.host, local: "ghost"), prompt: "p")) } == .notFound)
        #expect(try await r.now().agents == r.session.agents)
        try await r.f.store.updateSession(r.session.id) { $0.status = .missing }
        #expect(await code { try await r.create() } == .invalidRequest)
        try await r.f.store.updateSession(r.session.id) { $0.status = .archived }
        #expect(await code { try await r.create() } == .invalidRequest)
        #expect(try await r.now().agents == r.session.agents)
        await r.finish()
    }

    /// As `session.create`: the agent stays, and the client learns why its first prompt didn't start.
    @Test func aFirstPromptThatCannotStartIsReportedAndTheAgentStays() async throws {
        let r = try await rig()
        try ManagerFixture.writeConfig(paths: r.f.paths, fake: r.f.fake, claudeHome: r.f.claudeHome, binaryPath: r.f.unrunnableBinary())
        let created = try await r.create()
        #expect(created.promptError?.code == .launchFailed)
        #expect(created.session.agents.count == 2)
        await r.finish()
    }

    /// Two agents of one session start together: neither is refused because the other's prompt is starting.
    @Test func promptsToTwoAgentsNeverRefuseEachOther() async throws {
        let r = try await rig()
        try r.f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        try r.f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        let second = AgentID(host: ManagerFixture.host, local: "second")
        try await r.f.store.updateSession(r.session.id) { $0.agents.append(Agent(id: second, conversationID: nil, previousConversationIDs: [])) }
        async let one: Void = r.f.manager.prompt(AgentPromptParams(agentID: r.first, text: "one"))
        async let two: Void = r.f.manager.prompt(AgentPromptParams(agentID: second, text: "two"))
        _ = try await (one, two)
        #expect(await r.eventually { await r.f.store.session(r.session.id)?.agents.allSatisfy(\.unread) == true })
        await r.finish()
    }

    // MARK: Closing

    @Test func closingTheLastAgentLeavesAUsableSessionWithoutAny() async throws {
        let r = try await rig()
        _ = try await r.f.answeredTurn(r.session)
        try await r.f.store.applyLayout([.openTab(.tasks(r.first), in: .bottom, at: nil), .openTab(.diff, in: .side, at: nil)], to: r.session.id)
        let closed = try await r.close(r.first)
        #expect(closed.agents.isEmpty && closed.status == .idle && !closed.unread)
        #expect(closed.closedAgents?.map(\.id) == [r.first])
        #expect(closed.effectiveLayout.main.isEmpty && closed.effectiveLayout.bottom.isEmpty && closed.effectiveLayout.side == [.diff])
        #expect(await !r.f.agents.isProcessRunning(r.first))
        #expect(await r.f.agents.runnerCountForTesting == 0)
        #expect(await code { try await r.f.manager.prompt(AgentPromptParams(agentID: r.first, text: "hi")) } == .notFound)

        try r.f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        #expect(try await r.create().session.agents.count == 1, "and an agent can be added again")
        await r.finish()
    }

    @Test func aWorkingAgentIsClosedOnlyByForceAndIsStoppedQuietly() async throws {
        let r = try await rig()
        try r.f.fake.enqueue(Self.working)
        try await r.f.manager.prompt(AgentPromptParams(agentID: r.first, text: "one"))
        try await r.f.manager.prompt(AgentPromptParams(agentID: r.first, text: "two"))
        #expect(await code { try await r.close(r.first) } == .workRunning)
        #expect(try await r.now().agents.count == 1)
        #expect(await r.f.agents.isProcessRunning(r.first))

        let closed = try await r.close(r.first, force: true)
        #expect(closed.status == .idle && closed.agents.isEmpty)
        let kept = try #require(closed.closedAgents?.first)
        #expect(kept.turn == nil && kept.lastExit == nil && !kept.unread && kept.conversationID != nil)
        #expect(await !r.f.agents.isProcessRunning(r.first))
        await r.finish()
    }

    @Test func aBackgroundTaskCountsAsWork() async throws {
        let r = try await rig()
        try await r.f.store.updateSession(r.session.id) { $0.agents[0].runningTasks = 1 }
        #expect(await code { try await r.close(r.first) } == .workRunning)
        #expect(try await r.close(r.first, force: true).closedAgents?.first?.runningTasks == nil)
        await r.finish()
    }

    @Test func closingOneAgentLeavesTheOtherWorking() async throws {
        let r = try await rig()
        try r.f.fake.enqueue(Self.working)
        let second = try #require(try await r.create().session.agents.last?.id)
        let closed = try await r.close(r.first)
        #expect(closed.agents.map(\.id) == [second] && closed.status == .running)
        #expect(await r.f.agents.isProcessRunning(second))
        #expect(await code { try await r.close(r.first) } == .notFound)
        await r.finish()
    }

    /// The closing agent's process takes a while to stop: a prompt to its neighbour waits for that.
    @Test func aPromptDuringACloseWaitsInsteadOfBeingRefused() async throws {
        let r = try await rig()
        try r.f.fake.enqueue(Self.working)
        try r.f.fake.enqueue(Self.working)
        let second = try #require(try await r.create().session.agents.last?.id)
        let (manager, id, first) = (r.f.manager, r.session.id, r.first)
        let prompt = Mutex<Task<Void, any Error>?>(nil)
        await manager.setAfterStopForTesting {
            prompt.withLock { $0 = Task { try await manager.prompt(AgentPromptParams(agentID: first, text: "meanwhile")) } }
            #expect(await TerminalProbe.eventually { await manager.operationWaiterCount(id) == 1 })
        }
        _ = try await r.close(second, force: true)
        await manager.setAfterStopForTesting(nil)
        try await prompt.withLock { $0 }?.value
        #expect(await r.f.agents.isInTurn(first))
        await r.finish()
    }

    @Test func aCloseThatCantBeSavedChangesNothing() async throws {
        let r = try await rig()
        try r.f.fake.enqueue(Self.working)
        try await r.f.manager.prompt(AgentPromptParams(agentID: r.first, text: "one"))
        try await r.f.manager.prompt(AgentPromptParams(agentID: r.first, text: "two"))
        await r.f.store.flush()
        try StateRows.failWrites(r.f.paths, of: "session")
        #expect(await code { try await r.close(r.first, force: true) } == .internalError)
        let session = try await r.now()
        #expect(session.agents.map(\.id) == [r.first] && session.closedAgents == nil)
        #expect(await r.f.agents.isInTurn(r.first))
        let queue = await r.f.agents.queue(of: r.first, in: session)
        #expect(queue.items.map(\.text) == ["two"] && !queue.paused, "still sent when the turn ends")
        await r.finish()
    }

    // MARK: Reopening

    @Test func reopeningBringsBackTheConversationAndThePausedQueue() async throws {
        let r = try await rig(recordConversations: true)
        try r.f.fake.enqueue(Self.working)
        try await r.f.manager.prompt(AgentPromptParams(agentID: r.first, text: "one"))
        try await r.f.manager.prompt(AgentPromptParams(agentID: r.first, text: "two"))
        let conversation = try await r.now().agents[0].conversationID
        // Its start is on the agent before the close cuts it off: else the subscribe below fills `effective` in from the
        // stored conversation, between the two reopens compared at the end (#1574).
        #expect(await r.eventually { await r.f.store.session(r.session.id)?.agents.first?.effective != nil })
        _ = try await r.close(r.first, force: true)
        #expect(r.f.queueLog(r.session).read(r.first).items.map(\.text) == ["two"], "the queue outlives the close")

        let back = try await r.reopen(r.first)
        #expect(back.closedAgents == nil)
        #expect(back.agents.map(\.id) == [r.first] && back.agents[0].conversationID == conversation && conversation != nil)
        #expect(back.effectiveLayout.main == [.agent(r.first)])
        #expect(back.status == .idle, "nothing starts by itself")
        let (snapshot, _) = try await r.f.agents.subscribe(r.first)
        #expect(snapshot.conversation.queue?.items.map(\.text) == ["two"])
        #expect(snapshot.conversation.queue?.paused == true)
        #expect(snapshot.conversation.items.contains { if case .user(let message) = $0 { message.text == "one" } else { false } })
        let again = try await r.reopen(r.first)
        // Not the whole session: its git summary may be read meanwhile.
        #expect(again.agents == back.agents)
        #expect(again.closedAgents == nil)
        #expect(again.layout == back.layout)
        #expect(again.lastActivityAt == back.lastActivityAt, "an open agent is left as it is")
        await r.finish()
    }

    @Test func aReopenedAgentGoesLastAndLosesAPinToARemovedAccount() async throws {
        let r = try await rig()
        let second = AgentID(host: ManagerFixture.host, local: "second")
        try await r.f.store.updateSession(r.session.id) {
            $0.agents[0].accountID = "gone"
            $0.agents.append(Agent(id: second, conversationID: nil, previousConversationIDs: []))
        }
        try await r.f.store.applyLayout(.openTab(.diff, in: .side, at: nil), to: r.session.id)
        _ = try await r.close(r.first)
        let back = try await r.reopen(r.first)
        #expect(back.agents.map(\.id) == [second, r.first])
        #expect(back.effectiveLayout.main == [.agent(second), .agent(r.first)])
        #expect(back.agents[1].accountID == nil)
        await r.finish()
    }

    @Test func reopeningNeedsAClosedAgentOfALiveSession() async throws {
        let r = try await rig()
        #expect(await code { try await r.reopen(AgentID(host: ManagerFixture.host, local: "ghost")) } == .notFound)
        _ = try await r.close(r.first)
        try await r.f.store.updateSession(r.session.id) { $0.status = .archived }
        #expect(await code { try await r.reopen(r.first) } == .invalidRequest)
        await r.finish()
    }

    /// A closed agent still owns what it left on disk, and its id is never given to another.
    @Test func aClosedAgentKeepsItsFilesAndItsId() async throws {
        let r = try await rig()
        try r.f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        _ = try await r.create(id: Self.pending)
        #expect(await r.eventually { await r.f.store.session(r.session.id)?.agents[1].unread == true })
        _ = try await r.close(Self.pending)
        #expect(await r.f.store.session(containingAgent: Self.pending) == nil)
        #expect(await r.f.store.session(owningAgent: Self.pending)?.id == r.session.id)
        #expect(await code { try await r.create(id: Self.pending) } == .invalidRequest)
        let service = AttachmentService.make(paths: r.f.paths, host: ManagerFixture.host, sessions: r.f.store, database: r.f.database)
        #expect(try await service.session(of: Self.pending) == r.session.id)
        #expect(await ConversationLog.owners(in: r.f.store)(Self.pending)?.0.sessionID == r.session.id.description)
        await r.finish()
    }

    @Test func theClosedAgentsSurviveARestart() async throws {
        let r = try await rig()
        _ = try await r.close(r.first)
        await r.f.store.flush()
        let reloaded = StateStore(paths: r.f.paths, hub: EventHub())
        _ = try await reloaded.load()
        #expect(await reloaded.session(r.session.id)?.closedAgents?.map(\.id) == [r.first])
        #expect(await reloaded.session(r.session.id)?.agents.isEmpty == true)
        await r.finish()
    }

    // MARK: Names

    @Test func anAgentIsNamedFromItsFirstPromptUntilThePersonNamesIt() async throws {
        let r = try await rig()
        let namer = RecordingNamer()
        await r.f.manager.setNamer(namer)
        try r.f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        let second = try #require(try await r.create("Review the diff").session.agents.last)
        #expect(second.title == "Review the diff" && second.name == nil)
        #expect(await namer.agentPrompts == ["Review the diff"])
        #expect(try await r.now().name(of: second.id) == "Review the diff")

        let renamed = try await r.f.manager.renameAgent(AgentRenameParams(agentID: second.id, name: " Reviewer\n"))
        #expect(renamed.name(of: second.id) == "Reviewer")
        let cleared = try await r.f.manager.renameAgent(AgentRenameParams(agentID: second.id, name: "  "))
        #expect(cleared.agents[1].name == nil && cleared.name(of: second.id) == "Review the diff")
        #expect(await code { try await r.f.manager.renameAgent(AgentRenameParams(agentID: Self.pending, name: "x")) } == .notFound)
        await r.finish()
    }

    /// An agent made without a prompt takes its name from the first one it gets; a clear starts over.
    @Test func theFirstPromptOfAConversationNamesTheAgent() async throws {
        let r = try await rig()
        #expect(r.session.agents[0].title == nil)
        _ = try await r.f.answeredTurn(r.session)
        #expect(await r.eventually { await r.f.store.session(r.session.id)?.agents[0].title == "hello" })
        try r.f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        #expect(try await r.f.manager.clearAgent(AgentTarget(agentID: r.first)).title == nil)
        await r.finish()
    }

    // MARK: Requests

    @Test func theRequestsReachTheManager() async throws {
        let r = try await rig()
        let handler = RequestHandler(manager: r.f.manager, store: r.f.store, agents: r.f.agents, terminals: r.f.terminals, hostID: ManagerFixture.host, gate: .test)
        try r.f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        guard case .sessionCreated(let created) = await handler.handle(.agentCreate(AgentCreateParams(sessionID: r.session.id, prompt: "hi"))) else {
            Issue.record("agent.create answers sessionCreated"); return
        }
        let second = try #require(created.session.agents.last?.id)
        guard case .session(let renamed) = await handler.handle(.agentRename(AgentRenameParams(agentID: second, name: "B"))),
              case .session(let closed) = await handler.handle(.agentClose(AgentCloseParams(agentID: second, force: true))),
              case .session(let back) = await handler.handle(.agentReopen(AgentTarget(agentID: second))) else {
            Issue.record("the others answer session"); return
        }
        #expect(renamed.agents.last?.name == "B" && closed.agents.count == 1 && back.agents.last?.name == "B")
        await r.finish()
    }

    /// An agent's tab goes only with its agent, or a client could hide a working one.
    @Test func aLayoutChangeNeverClosesAnAgent() async throws {
        let r = try await rig()
        #expect(await code { try await r.f.manager.applyLayout(LayoutApplyParams(sessionID: r.session.id, op: .closeTab(.agent(r.first)))) } == .invalidRequest)
        _ = try await r.close(r.first)
        #expect(await code {
            try await r.f.manager.applyLayout(LayoutApplyParams(sessionID: r.session.id, op: .openTab(.agent(r.first), in: .main, at: nil)))
        } == .notFound)
        await r.finish()
    }
}
