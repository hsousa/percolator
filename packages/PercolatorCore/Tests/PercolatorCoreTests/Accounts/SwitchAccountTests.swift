import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `session.setAccount` with `restart` (#140): switching a started session's account clears every started agent like `/clear`
/// and re-pins, in one operation guard hold.
@Suite(.timeLimit(.minutes(1))) struct SwitchAccountTests {
    /// What a refused switch must leave alone.
    private struct Pinned: Equatable {
        var accountID: AccountID?
        var conversationIDs: [String?]
        var previousConversationIDs: [[String]]
        var limits: [AgentLimit?]
        var queues: [[String]]
    }

    private static func pinned(_ f: ManagerFixture, _ id: SessionID) async throws -> Pinned {
        let session = try #require(await f.store.session(id))
        var queues: [[String]] = []
        for agent in session.agents { queues.append(await f.agents.queue(of: agent.id, in: session).items.map(\.id)) }
        return Pinned(
            accountID: session.accountID, conversationIDs: session.agents.map(\.conversationID),
            previousConversationIDs: session.agents.map(\.previousConversationIDs), limits: session.agents.map(\.limit), queues: queues
        )
    }

    private static func switchAccount(_ f: ManagerFixture, _ session: Session, to account: AccountID?, restart: Bool? = true) async throws -> Session {
        try await f.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: account, restart: restart))
    }

    /// No turn settle runs queue dispatch: a settle that finds the prompt queued below takes the session's guard (to pause
    /// it), which would race the switch into `sessionBusy`.
    private static func noQueueDispatch(_ f: ManagerFixture) async {
        await f.agents.setTurnSettledHandler(nil)
    }

    /// Queues a prompt, paused so a turn's settle can't dispatch it under the test.
    private static func queuePrompt(_ f: ManagerFixture, _ session: Session) async {
        await f.agents.mutateQueue(session.agents[0].id, in: session) {
            $0.items.append(QueuedPrompt(id: "q1", text: "later", queuedAt: ManagerFixture.now))
            $0.paused = true
        }
    }

    /// A root session pinned to a new "Work" account; also registers "Home" to switch to.
    private static func pinnedSession(_ f: ManagerFixture) async throws -> (session: Session, work: AccountID, home: AccountID) {
        let work = try await f.accounts.create(label: "Work").id
        let home = try await f.accounts.create(label: "Home").id
        let created = try await f.rootSession()
        let session = try await f.manager.setSessionAccount(SetAccountParams(sessionID: created.id, accountID: work))
        return (session, work, home)
    }

    // MARK: What the switch does

    @Test(.timeLimit(.minutes(1)))
    func aRestartSwitchClearsTheConversationAndRepins() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let (session, _, home) = try await Self.pinnedSession(f)
        let agent = session.agents[0].id
        let oldID = try await f.answeredTurn(session, steps: ManagerFixture.taskTurn)
        let (turns, tasks) = f.logs(session)
        #expect(await TerminalProbe.eventually { turns.read(agent).count == 1 && tasks.read(agent).count == 1 })
        let (_, stream) = try await f.agents.subscribe(agent)
        var events = stream.makeAsyncIterator()

        let switched = try await Self.switchAccount(f, session, to: home)
        #expect(switched.accountID == home)
        #expect(switched.agents[0].conversationID == nil)
        #expect(switched.agents[0].previousConversationIDs.last == oldID)
        #expect(switched.agents[0].context == nil && switched.agents[0].turn == nil && switched.agents[0].lastExit == nil)
        #expect(switched.status == .idle)
        #expect(await f.store.session(session.id) == switched)
        let seen = await events.collect { $0 == .conversationCleared }
        #expect(seen.last == .conversationCleared)
        #expect(turns.read(agent).isEmpty)
        #expect(tasks.read(agent).isEmpty)
        #expect(await f.agents.isProcessRunning(agent) == false)
        #expect(await f.agents.conversation(of: agent) == Conversation())
    }

    @Test(.timeLimit(.minutes(1)), arguments: [nil, false] as [Bool?])
    func withoutRestartAStartedSessionIsStillLocked(restart: Bool?) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, work, home) = try await Self.pinnedSession(f)
        _ = try await f.answeredTurn(session)
        let before = try await Self.pinned(f, session.id)
        #expect(before.accountID == work)

        await expectAccountError(.accountLocked) { try await Self.switchAccount(f, session, to: home, restart: restart) }
        #expect(try await Self.pinned(f, session.id) == before)
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func aRestartSwitchResetsLimitsAndTheirTimers() async throws {
        let f = try await ManagerFixture.make(recordTurns: true, agentClock: ManualClock())
        defer { f.temp.remove() }
        let (session, _, home) = try await Self.pinnedSession(f)
        let agent = session.agents[0].id
        _ = try await f.answeredTurn(session)
        let limit = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(3600))
        await f.agents.recordForTesting(.limitReached(limit), agent: agent, session: session.id)
        #expect(await f.agents.limitTimerCount == 1)
        #expect(await f.store.session(session.id)?.agents[0].limit != nil)

        let switched = try await Self.switchAccount(f, session, to: home)
        #expect(switched.agents[0].limit == nil)
        #expect(await f.store.session(session.id)?.agents[0].limit == nil)
        #expect(await f.agents.limitTimerCount == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRestartSwitchDropsTheQueue() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        await Self.noQueueDispatch(f)
        let (session, _, home) = try await Self.pinnedSession(f)
        let agent = session.agents[0].id
        _ = try await f.answeredTurn(session)
        await Self.queuePrompt(f, session)
        let log = PromptQueueLog(directory: f.paths.projectDirectory(session.projectID).appending(path: "queue", directoryHint: .isDirectory))
        let file = try #require(log.url(for: agent))
        #expect(FileManager.default.fileExists(atPath: file.path))

        let switched = try await Self.switchAccount(f, session, to: home)
        #expect(await f.agents.queue(of: agent, in: switched).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test(.timeLimit(.minutes(1)))
    func aRestartSwitchClearsEveryStartedAgent() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let (created, _, home) = try await Self.pinnedSession(f)
        let second = AgentID(host: ManagerFixture.host, local: "second")
        let third = AgentID(host: ManagerFixture.host, local: "third")
        let session = try await f.store.updateSession(created.id) {
            $0.agents.append(Agent(id: second, conversationID: nil, previousConversationIDs: []))
            $0.agents.append(Agent(id: third, conversationID: nil, previousConversationIDs: ["older"]))
        }
        let firstID = try await f.answeredTurn(session, agent: 0)
        let secondID = try await f.answeredTurn(session, agent: 1, steps: ManagerFixture.taskTurn)
        let (turns, _) = f.logs(session)
        #expect(await TerminalProbe.eventually { turns.read(second).count == 1 })
        #expect(await f.agents.conversation(of: second) != Conversation())
        let limit = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(3600))
        try await f.store.updateSession(session.id) { $0.agents[2].limit = limit }

        let switched = try await Self.switchAccount(f, session, to: home)
        #expect(switched.accountID == home)
        #expect(switched.agents.map(\.conversationID) == [nil, nil, nil])
        #expect(switched.agents[0].previousConversationIDs == [firstID])
        #expect(switched.agents[1].previousConversationIDs == [secondID])
        // Never started: nothing to clear, but its limit was the old account's.
        #expect(switched.agents[2].previousConversationIDs == ["older"])
        #expect(switched.agents.map(\.limit) == [nil, nil, nil])
        #expect(await f.agents.isProcessRunning(session.agents[0].id) == false)
        #expect(await f.agents.isProcessRunning(second) == false)
        #expect(await f.agents.conversation(of: second) == Conversation())
        #expect(turns.read(second).isEmpty)
    }

    // MARK: Refusals

    @Test(.timeLimit(.minutes(1)))
    func aRestartSwitchIsRefusedWhileATurnRuns() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, _, home) = try await Self.pinnedSession(f)
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("partial", messageID: "msg_9"), "#hang"])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "long task"))
        _ = await events.statuses(of: session.id, from: .idle, until: .running)
        await Self.queuePrompt(f, session)
        let before = try await Self.pinned(f, session.id)

        await expectAccountError(.turnActive) { try await Self.switchAccount(f, session, to: home) }
        #expect(try await Self.pinned(f, session.id) == before)
        #expect(await f.agents.isProcessRunning(agent))
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aRestartSwitchIsRefusedWhileAnApprovalIsPending() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, _, home) = try await Self.pinnedSession(f)
        let agent = session.agents[0].id
        try f.fake.enqueue([
            "#await", FakeLine.initialize(), FakeLine.toolUse(id: "t1", command: "ls"),
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls"), "#hang",
        ])
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "list"))
        #expect(await TerminalProbe.eventually { await f.agents.conversation(of: agent).pendingRequests.count == 1 })
        await Self.queuePrompt(f, session)
        let before = try await Self.pinned(f, session.id)

        await expectAccountError(.turnActive) { try await Self.switchAccount(f, session, to: home) }
        #expect(try await Self.pinned(f, session.id) == before)
        #expect(await f.agents.conversation(of: agent).pendingRequests.count == 1)
        await f.agents.stop([agent])
    }

    /// One busy agent refuses the whole switch: the idle started agent beside it is not cleared either.
    @Test(.timeLimit(.minutes(1)))
    func oneBusyAgentRefusesTheSwitchForAll() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (created, _, home) = try await Self.pinnedSession(f)
        let second = AgentID(host: ManagerFixture.host, local: "second")
        let session = try await f.store.updateSession(created.id) {
            $0.agents.append(Agent(id: second, conversationID: UUID().uuidString.lowercased(), previousConversationIDs: []))
        }
        let agent = session.agents[0].id
        try f.fake.enqueue(["#await", FakeLine.initialize(), "#hang"])
        var events = f.hub.subscribe().makeAsyncIterator()
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "long task"))
        _ = await events.statuses(of: session.id, from: .idle, until: .running)
        let before = try await Self.pinned(f, session.id)

        await expectAccountError(.turnActive) { try await Self.switchAccount(f, session, to: home) }
        #expect(try await Self.pinned(f, session.id) == before)
        await f.agents.stop([agent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aRestartSwitchIsRefusedInTerminalMode() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let home = try await f.accounts.create(label: "Home").id
        let idle = try await idleAgent(f)
        _ = try await handOff(f, idle.agent)
        let before = try await Self.pinned(f, idle.session.id)

        await expectAccountError(.inTerminal) { try await Self.switchAccount(f, idle.session, to: home) }
        #expect(try await Self.pinned(f, idle.session.id) == before)
        #expect(before.conversationIDs == [idle.claudeID])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [SessionStatus.archived, SessionStatus.missing])
    func anArchivedOrMissingSessionIsRefusedWithInvalidRequest(status: SessionStatus) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, _, home) = try await Self.pinnedSession(f)
        try await f.store.updateSession(session.id) {
            $0.agents[0].conversationID = UUID().uuidString.lowercased()
            $0.status = status
        }
        await Self.queuePrompt(f, session)
        let before = try await Self.pinned(f, session.id)

        await expectAccountError(.invalidRequest) { try await Self.switchAccount(f, session, to: home) }
        #expect(try await Self.pinned(f, session.id) == before)
        #expect(await f.store.session(session.id)?.status == status)
    }

    /// Nothing to clear in a missing workspace: like `/clear` with no conversation, the restart is a plain set.
    @Test(.timeLimit(.minutes(1)))
    func aMissingNeverPromptedSessionWithRestartIsAPlainSet() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, _, home) = try await Self.pinnedSession(f)
        try await f.store.updateSession(session.id) { $0.status = .missing }

        let switched = try await Self.switchAccount(f, session, to: home)
        #expect(switched.accountID == home)
        #expect(switched.status == .missing)
        #expect(await f.store.session(session.id)?.accountID == home)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingStartedSessionWithItsOwnPinIsANoOp() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, work, _) = try await Self.pinnedSession(f)
        let stored = try await f.store.updateSession(session.id) {
            $0.agents[0].conversationID = UUID().uuidString.lowercased()
            $0.status = .missing
        }
        let before = try await Self.pinned(f, session.id)

        let result = try await Self.switchAccount(f, session, to: work)
        #expect(result == stored)
        #expect(try await Self.pinned(f, session.id) == before)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownAccountIsUnavailableAndNothingChanges() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, _, _) = try await Self.pinnedSession(f)
        _ = try await f.answeredTurn(session)
        await Self.queuePrompt(f, session)
        let before = try await Self.pinned(f, session.id)

        await expectAccountError(.accountUnavailable) { try await Self.switchAccount(f, session, to: "ghost") }
        #expect(try await Self.pinned(f, session.id) == before)
        await f.agents.stop([session.agents[0].id])
    }

    // MARK: No-ops and plain sets

    @Test(.timeLimit(.minutes(1)))
    func switchingToTheSameAccountWithRestartKeepsTheConversation() async throws {
        let f = try await ManagerFixture.make(agentClock: ManualClock())
        defer { f.temp.remove() }
        await Self.noQueueDispatch(f)
        let (session, work, _) = try await Self.pinnedSession(f)
        let agent = session.agents[0].id
        _ = try await f.answeredTurn(session)
        let limit = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(3600))
        await f.agents.recordForTesting(.limitReached(limit), agent: agent, session: session.id)
        await Self.queuePrompt(f, session)
        let before = try await Self.pinned(f, session.id)
        let stored = try #require(await f.store.session(session.id))

        let result = try await Self.switchAccount(f, session, to: work)
        #expect(result == stored)
        #expect(try await Self.pinned(f, session.id) == before)
        #expect(await f.agents.limitTimerCount == 1)
        #expect(await f.agents.isProcessRunning(agent))
        await f.agents.forget([agent])
    }

    /// Re-choosing a started session's own account without `restart` (another client's picker) is a no-op, not `accountLocked`.
    @Test(.timeLimit(.minutes(1)), arguments: [nil, false] as [Bool?])
    func theSameAccountWithoutRestartIsANoOpOnAStartedSession(restart: Bool?) async throws {
        let f = try await ManagerFixture.make(agentClock: ManualClock())
        defer { f.temp.remove() }
        await Self.noQueueDispatch(f)
        let (session, work, _) = try await Self.pinnedSession(f)
        let agent = session.agents[0].id
        let oldID = try await f.answeredTurn(session)
        let limit = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(3600))
        await f.agents.recordForTesting(.limitReached(limit), agent: agent, session: session.id)
        let before = try await Self.pinned(f, session.id)
        let stored = try #require(await f.store.session(session.id))

        let result = try await Self.switchAccount(f, session, to: work, restart: restart)
        #expect(result == stored)
        #expect(result.agents[0].conversationID == oldID)
        #expect(try await Self.pinned(f, session.id) == before)
        #expect(await f.agents.limitTimerCount == 1)
        await f.agents.forget([agent])
    }

    /// The System account is stored as no pin: asking for it on an unpinned session is the same account.
    @Test(.timeLimit(.minutes(1)))
    func switchingAnUnpinnedSessionToTheSystemAccountKeepsTheConversation() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let oldID = try await f.answeredTurn(session)

        let result = try await Self.switchAccount(f, session, to: Account.defaultID)
        #expect(result.accountID == nil)
        #expect(result.agents[0].conversationID == oldID)
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func restartOnANeverPromptedSessionIsAPlainSet() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, _, home) = try await Self.pinnedSession(f)
        let limit = AgentLimit(kind: .session, resetsAt: ManagerFixture.now.addingTimeInterval(3600))
        try await f.store.updateSession(session.id) { $0.agents[0].limit = limit }

        let switched = try await Self.switchAccount(f, session, to: home)
        #expect(switched.accountID == home)
        #expect(switched.agents[0].conversationID == nil)
        #expect(switched.agents[0].previousConversationIDs.isEmpty)
        #expect(switched.agents[0].limit == nil)
    }

    // MARK: Persistence and the next prompt

    @Test(.timeLimit(.minutes(1)))
    func theSwitchSurvivesADaemonRestart() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let (session, _, home) = try await Self.pinnedSession(f)
        let oldID = try await f.answeredTurn(session)
        _ = try await Self.switchAccount(f, session, to: home)

        await f.store.flush()
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        let stored = try #require(await reloaded.session(session.id))
        #expect(stored.accountID == home)
        #expect(stored.agents[0].conversationID == nil)
        #expect(stored.agents[0].previousConversationIDs == [oldID])
    }

    @Test(.timeLimit(.minutes(1)))
    func theNextPromptAfterASwitchStartsANewConversationUnderTheNewAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        // No config `CLAUDE_CONFIG_DIR`, which would override the account's.
        let json = #"{"claude": {"binaryPath": "\#(f.fake.executable.path)"}, "env": {"FAKE_CLAUDE_DIR": "\#(f.fake.directory.path)"}}"#
        try json.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
        let (session, work, home) = try await Self.pinnedSession(f)
        let oldID = try await f.answeredTurn(session)
        #expect(await TerminalProbe.eventually { f.fake.launchEnvironments().count == 1 })
        #expect(f.fake.launchEnvironments().first?[AccountEnvironment.configVariable] == (await f.accounts.configDirectory(work)).path)

        _ = try await Self.switchAccount(f, session, to: home)
        let newID = try await f.answeredTurn(session)
        #expect(newID != oldID)
        let launches = f.fake.launches()
        #expect(launches.count == 2)
        #expect(launches.last?.suffix(2) == ["--session-id", newID])
        #expect(launches.last?.contains("--resume") == false)
        #expect(await TerminalProbe.eventually { f.fake.launchEnvironments().count == 2 })
        let environment = try #require(f.fake.launchEnvironments().last)
        #expect(environment[AccountEnvironment.configVariable] == (await f.accounts.configDirectory(home)).path)
        #expect(environment[AccountEnvironment.credentialVariable] == (await f.accounts.credentialDirectory(home)).path)
        await f.agents.stop([session.agents[0].id])
    }
}
