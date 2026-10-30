import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Records what a hook running inside the supervisor saw (hooks are `@Sendable`).
private actor Caught {
    private(set) var code: ProtocolError.Code?
    func set(_ code: ProtocolError.Code?) { self.code = code }
}

/// Runs an action the first time it is asked to and never again (a seam that fires on every load must act once).
private actor Once {
    private var done = false
    func run(_ action: @Sendable () async -> Void) async {
        guard !done else { return }
        done = true
        await action()
    }
}

/// `/clear` (#122): a fresh Claude session in the same tab.
@Suite struct ClearAgentTests {
    private func handler(_ f: ManagerFixture) -> RequestHandler {
        RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
    }

    /// Runs one finished text turn, so the agent has a Claude conversation; returns its Claude session id.
    private static func answeredTurn(_ f: ManagerFixture, _ session: Session, steps: [String]? = nil) async throws -> String {
        let agent = session.agents[0].id
        try f.fake.enqueue(steps ?? FakeLine.textTurn(reply: "Hi"))
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hello"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        return try #require(await f.store.session(session.id)?.agents[0].claudeSessionID)
    }

    /// A turn that runs one background command to completion: leaves a turn result in the `TurnLog` and a task in the `TaskLog`.
    private static let taskTurn = [
        "#await", FakeLine.initialize(),
        FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
        FakeLine.taskUpdated(id: "b1", status: "completed", endMs: 1_792_000_005_000),
        FakeLine.text("Hi"), FakeLine.result("Hi"),
    ]

    private func logs(_ f: ManagerFixture, _ session: Session) -> (turns: TurnLog, tasks: TaskLog) {
        let directory = f.paths.projectDirectory(session.projectID)
        return (
            TurnLog(directory: directory.appending(path: "turns", directoryHint: .isDirectory)),
            TaskLog(directory: directory.appending(path: "tasks", directoryHint: .isDirectory))
        )
    }

    // MARK: What clearing does

    @Test(.timeLimit(.minutes(1)))
    func clearingResetsTheAgentAndKeepsTheOldIdInItsHistory() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let oldID = try await Self.answeredTurn(f, session, steps: Self.taskTurn)
        let (turns, tasks) = logs(f, session)
        #expect(await TerminalProbe.eventually { turns.read(agent).count == 1 && tasks.read(agent).count == 1 })
        // State a clear must wipe (context, last exit, status) and state it must keep (the agent's own picks, `unread`).
        let picks = AgentSettings(model: "opus")
        try await f.store.updateSession(session.id) {
            $0.agents[0].context = ContextUsage(usedTokens: 10, windowTokens: 100)
            $0.agents[0].lastExit = AgentExit(reason: .crashed, message: "x", at: ManagerFixture.now)
            $0.agents[0].settings = picks
            $0.status = .stopped
        }

        let unreadBefore = try #require(await f.store.session(session.id)).unread

        let cleared = try await f.manager.clearAgent(AgentTarget(agentID: agent))
        #expect(cleared.claudeSessionID == nil)
        #expect(cleared.previousClaudeSessionIDs == [oldID])
        #expect(cleared.context == nil && cleared.turn == nil && cleared.lastExit == nil)
        #expect(cleared.settings == picks)
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.agents[0] == cleared)
        #expect(stored.status == .idle)
        #expect(stored.unread == unreadBefore)

        #expect(turns.read(agent).isEmpty)
        #expect(tasks.read(agent).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: try #require(tasks.url(for: agent)).path))
        #expect(await f.agents.bookCountForTesting == 0)
        #expect(await f.agents.runnerCountForTesting == 0)
        #expect(await f.agents.isProcessRunning(agent) == false)
        #expect(await f.agents.conversation(of: agent) == Conversation())
    }

    /// The limit belongs to the account, not to the conversation: a clear leaves it, and its reset timer, alone (so no false
    /// `limitReset` notification fires and the `LimitBanner` stays).
    @Test(.timeLimit(.minutes(1)))
    func clearingWithABackgroundCommandStillRunningDropsItsCount() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        // The turn ends with its background command still running.
        _ = try await Self.answeredTurn(f, session, steps: [
            "#await", FakeLine.initialize(),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.text("Hi"), FakeLine.result("Hi"),
            "#hang",
        ])
        #expect(await TerminalProbe.eventually { await f.store.session(session.id)?.agents[0].runningTasks == 1 })

        let cleared = try await f.manager.clearAgent(AgentTarget(agentID: agent))
        // The book and its tasks are gone with the conversation, and nothing reports them after the clear.
        #expect(cleared.runningTasks == nil)
        #expect(await f.store.session(session.id)?.agents[0].runningTasks == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aUsageLimitAndItsTimerSurviveAClear() async throws {
        let clock = ManualClock()
        let f = try await ManagerFixture.make(recordTurns: true, agentClock: clock)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        _ = try await Self.answeredTurn(f, session)
        let limit = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(3600))
        await f.agents.recordForTesting(.limitReached(limit), agent: agent, session: session.id)
        #expect(await f.agents.limitTimerCount == 1)
        let before = try #require(await f.store.session(session.id)?.agents[0].limit)

        let cleared = try await f.manager.clearAgent(AgentTarget(agentID: agent))
        #expect(cleared.claudeSessionID == nil)
        #expect(cleared.limit == before)
        #expect(try #require(await f.store.session(session.id)?.agents[0].limit) == before)
        #expect(await f.agents.limitTimerCount == 1)
        await f.agents.forget([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func theNextPromptStartsANewClaudeSessionAndAnEmptyTranscript() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let oldID = try await Self.answeredTurn(f, session)
        _ = try await f.manager.clearAgent(AgentTarget(agentID: agent))

        let newID = try await Self.answeredTurn(f, session)
        #expect(newID != oldID)
        let launches = f.fake.launches()
        #expect(launches.count == 2)
        #expect(launches[1].suffix(2) == ["--session-id", newID])
        #expect(!launches[1].contains("--resume"))
        let stored = try #require(await f.store.session(session.id)?.agents[0])
        #expect(stored.previousClaudeSessionIDs == [oldID])
        // Only the new turn: prompt, reply, result.
        #expect(await f.agents.conversation(of: agent).items.count == 3)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func subscribersGetTheEventAndAResubscribeIsEmpty() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        _ = try await Self.answeredTurn(f, session)
        let (snapshot, events) = try await f.agents.subscribe(agent)
        #expect(!snapshot.conversation.items.isEmpty)
        var iterator = events.makeAsyncIterator()

        _ = try await f.manager.clearAgent(AgentTarget(agentID: agent))
        #expect(await iterator.next()?.event == .conversationCleared)
        // The hub drops the conversation after the event: the stream ends, and a resubscribe cannot rebuild from the old transcript.
        #expect(await iterator.next() == nil)
        let (fresh, _) = try await f.agents.subscribe(agent)
        #expect(fresh.conversation == Conversation())
        #expect(fresh.hasMore == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func clearingUnlocksTheAccountPinLikeANeverPromptedSession() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let session = try await f.rootSession()
        _ = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: work.id))
        try await f.store.updateSession(session.id) { $0.agents[0].claudeSessionID = UUID().uuidString.lowercased() }
        await expectAccountError(.accountLocked) {
            try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: nil))
        }

        _ = try await f.manager.clearAgent(AgentTarget(agentID: session.agents[0].id))
        let repinned = try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: nil))
        #expect(repinned.accountID == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func anAgentThatNeverRanIsANoOpThatPublishesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let before = try await f.agents.subscribe(agent).snapshot.seq

        let result = try await f.manager.clearAgent(AgentTarget(agentID: agent))
        #expect(result == session.agents[0])
        #expect(await f.store.session(session.id) == session)
        #expect(try await f.agents.subscribe(agent).snapshot.seq == before)
    }

    // MARK: Persistence

    @Test(.timeLimit(.minutes(1)))
    func aClearSurvivesADaemonRestartStateAndLogs() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        // The same turn as the first test: it leaves a turn result and a task on disk, so the empty logs below mean something.
        let oldID = try await Self.answeredTurn(f, session, steps: Self.taskTurn)
        let (turns, tasks) = logs(f, session)
        #expect(await TerminalProbe.eventually { turns.read(agent).count == 1 && tasks.read(agent).count == 1 })
        _ = try await f.manager.clearAgent(AgentTarget(agentID: agent))

        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        let stored = try #require(await reloaded.session(session.id)?.agents[0])
        #expect(stored.claudeSessionID == nil)
        #expect(stored.previousClaudeSessionIDs == [oldID])
        #expect(turns.read(agent).isEmpty)
        #expect(tasks.read(agent).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: try #require(tasks.url(for: agent)).path))
    }

    /// A clear after the idle sweep dropped the agent's task book: the log is removed without loading a book first.
    @Test(.timeLimit(.minutes(1)))
    func clearingAfterTheBookWasEvictedStillEmptiesTheTaskLog() async throws {
        let f = try await ManagerFixture.make(recordTurns: true, conversationIdleTimeout: .zero)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        _ = try await Self.answeredTurn(f, session, steps: Self.taskTurn)
        let (_, tasks) = logs(f, session)
        #expect(await TerminalProbe.eventually { tasks.read(agent).count == 1 })
        await f.agents.stop([agent])
        // The first sweep may only restart the idle clock; the book goes with the conversation.
        _ = await f.agents.evictIdleConversations()
        _ = await f.agents.evictIdleConversations()
        #expect(await f.agents.bookCountForTesting == 0)
        #expect(tasks.read(agent).count == 1)

        _ = try await f.manager.clearAgent(AgentTarget(agentID: agent))
        #expect(tasks.read(agent).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: try #require(tasks.url(for: agent)).path))
        #expect(await f.agents.bookCountForTesting == 0)
    }

    // MARK: Refusals

    @Test(.timeLimit(.minutes(1)))
    func aConversationInATerminalIsRefusedWithInTerminal() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let idle = try await idleAgent(f)
        _ = try await handOff(f, idle.agent)
        let error = await #expect(throws: ProtocolError.self) { try await f.manager.clearAgent(AgentTarget(agentID: idle.agent)) }
        #expect(error?.code == .inTerminal)
        #expect(try #require(await f.store.session(idle.session.id)).agents[0].claudeSessionID == idle.claudeID)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRunningTurnIsRefusedWithTurnActiveAndNothingChanges() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("partial", messageID: "msg_9"), "#hang"])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "long task"))
        _ = await events.statuses(of: session.id, from: .idle, until: .running)
        let before = try #require(await f.store.session(session.id)?.agents[0])

        let error = await #expect(throws: ProtocolError.self) { try await f.manager.clearAgent(AgentTarget(agentID: agent)) }
        #expect(error?.code == .turnActive)
        #expect(try #require(await f.store.session(session.id)?.agents[0].claudeSessionID) == before.claudeSessionID)
        #expect(await f.agents.isProcessRunning(agent))
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aPendingApprovalIsRefusedWithTurnActive() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(), FakeLine.toolUse(id: "t1", command: "ls"),
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls"), "#hang",
        ])
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "list"))
        #expect(await TerminalProbe.eventually { await f.agents.conversation(of: agent).pendingRequests.count == 1 })

        let error = await #expect(throws: ProtocolError.self) { try await f.manager.clearAgent(AgentTarget(agentID: agent)) }
        #expect(error?.code == .turnActive)
        #expect(await f.agents.conversation(of: agent).pendingRequests.count == 1)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [SessionStatus.archived, SessionStatus.missing])
    func anArchivedOrMissingSessionIsRefusedWithInvalidRequest(status: SessionStatus) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await f.store.updateSession(session.id) {
            $0.agents[0].claudeSessionID = UUID().uuidString.lowercased()
            $0.status = status
        }
        let error = await #expect(throws: ProtocolError.self) { try await f.manager.clearAgent(AgentTarget(agentID: session.agents[0].id)) }
        #expect(error?.code == .invalidRequest)
        #expect(await f.store.session(session.id)?.agents[0].claudeSessionID != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownAgentIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.clearAgent(AgentTarget(agentID: AgentID(host: ManagerFixture.host, local: "ghost")))
        }
        #expect(error?.code == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func aClearWhileAPromptIsLaunchingIsRefusedAsBusy() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        let caught = Caught()
        let manager = f.manager
        // Runs inside the prompt's operation guard, after the first prompt stored its Claude id.
        await f.agents.setBeforeLaunchForTesting {
            do {
                _ = try await manager.clearAgent(AgentTarget(agentID: agent))
                await caught.set(nil)
            } catch let error as ProtocolError {
                await caught.set(error.code)
            } catch {}
        }
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "hello"))
        #expect(await caught.code == .sessionBusy)
        // The prompt went through untouched.
        #expect(try #require(await f.store.session(session.id)?.agents[0].claudeSessionID).isEmpty == false)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aPromptWhileTheClearStopsTheProcessIsRefusedAsBusy() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        _ = try await Self.answeredTurn(f, session)
        let caught = Caught()
        let manager = f.manager
        // The exit the clear's own stop causes is recorded inside the clear's operation guard: a prompt now must be refused.
        await f.agents.setBeforeRecordForTesting { _ in
            do {
                try await manager.prompt(AgentPromptParams(agentID: agent, text: "too soon"))
                await caught.set(nil)
            } catch let error as ProtocolError {
                await caught.set(error.code)
            } catch {}
        }
        _ = try await f.manager.clearAgent(AgentTarget(agentID: agent))
        await f.agents.setBeforeRecordForTesting(nil)
        #expect(await caught.code == .sessionBusy)
        #expect(try #require(await f.store.session(session.id)?.agents[0]).claudeSessionID == nil)
        #expect(f.fake.launches().count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func aBackgroundTaskStillRunningWhenClearedEndsStopped() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        // The turn ends with a command still running in the background; the process idles, so the agent is not busy.
        _ = try await Self.answeredTurn(f, session, steps: [
            "#await", FakeLine.initialize(),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.backgroundBash(toolUseID: "toolu_1", taskID: "b1", outputFile: "/tmp/x/tasks/b1.output"),
            FakeLine.text("Started"), FakeLine.result("Started"), "#hang",
        ])
        #expect(await TerminalProbe.eventually { await f.agents.conversation(of: agent).tasks.first?.status == .running })
        #expect(await f.agents.isProcessRunning(agent))
        let (_, stream) = try await f.agents.subscribe(agent)
        var events = stream.makeAsyncIterator()

        _ = try await f.manager.clearAgent(AgentTarget(agentID: agent))
        // Stopping the process ends the task before the conversation is cleared: the last task update a follower sees is `stopped`.
        let seen = await events.collect { $0 == .conversationCleared }
        let lastTask = seen.compactMap { event -> AgentTask? in
            if case .taskUpdated(let task) = event { task } else { nil }
        }.last
        #expect(lastTask?.id == "b1")
        #expect(lastTask?.status == .stopped)
        #expect(seen.last == .conversationCleared)
        #expect(await f.agents.isProcessRunning(agent) == false)
        #expect(await f.agents.taskBookForTesting(agent, in: session).tasks.isEmpty)
    }

    /// A load (subscribe, history) that read the agent before the clear could rebuild the old transcript after the clear
    /// removed the conversation, and seed it back. The clear epoch makes it drop that rebuild and load the cleared agent.
    @Test(.timeLimit(.minutes(1)))
    func aSubscribeRacingTheClearNeverReseedsTheOldTranscript() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        // The agent points at a real (synthetic) Claude transcript, which a load rebuilds: a prompt and a reply with usage.
        let transcript = ConversationRebuildTests.transcript([
            ConversationRebuildTests.user("old question", at: nil),
            FakeLine.assistantUsage(input: 100, cacheRead: 0, cacheCreation: 0, output: 5),
        ])
        try await ConversationRebuildTests.install(transcript, for: session, in: f)
        // Control: a subscribe rebuilds the old conversation and seeds the old context, so the race below has something stale.
        #expect(try await f.agents.subscribe(agent).snapshot.conversation.items.isEmpty == false)
        #expect(try #require(await f.store.session(session.id)?.agents[0]).context != nil)
        await f.agents.discardConversation(agent)

        let once = Once()
        let manager = f.manager
        // The clear runs inside the load: after the transcript was rebuilt from the old session id, before it is seeded.
        await f.agents.setAfterRebuildForTesting {
            await once.run { _ = try? await manager.clearAgent(AgentTarget(agentID: agent)) }
        }
        let (snapshot, _) = try await f.agents.subscribe(agent)
        await f.agents.setAfterRebuildForTesting(nil)

        #expect(snapshot.conversation == Conversation())
        #expect(await f.agents.conversation(of: agent) == Conversation())
        let stored = try #require(await f.store.session(session.id)?.agents[0])
        #expect(stored.claudeSessionID == nil)
        #expect(stored.previousClaudeSessionIDs.count == 1)
        // The old transcript's context never landed on the cleared agent.
        #expect(stored.context == nil)
    }

    // MARK: Request handler

    @Test(.timeLimit(.minutes(1)))
    func theRequestHandlerAnswersWithTheAgentOrAFailure() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let response = await handler(f).handle(.agentClear(AgentTarget(agentID: agent)))
        #expect(response == .agent(session.agents[0]))
        guard case .failure(let error) = await handler(f).handle(.agentClear(AgentTarget(agentID: AgentID(host: ManagerFixture.host, local: "ghost")))) else {
            Issue.record("expected a failure"); return
        }
        #expect(error.code == .notFound)
    }
}
