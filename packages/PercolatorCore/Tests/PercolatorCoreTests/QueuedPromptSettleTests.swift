import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

extension SessionManager {
    func armSendNowForTesting(_ agentID: AgentID, item id: String = "q0") { sendNowArmed[agentID] = id }
}

/// Counts settled turns the manager has finished handling.
actor SettleCounter {
    private(set) var count = 0
    func bump() { count += 1 }

    /// Routes the supervisor's settled turns to `manager`, counting each once handled.
    func install(on f: ManagerFixture) async {
        let manager = f.manager
        await f.agents.setTurnSettledHandler { [self] agentID, sessionID, succeeded, housekeeping, turn in
            await manager.turnSettled(agentID, session: sessionID, succeeded: succeeded, housekeeping: housekeeping, turn: turn)
            await bump()
        }
    }
}

/// The settle paths of the prompt queue (#148): races between a turn's end and a prompt, a late settle, and the sessions a
/// settle must leave alone. Most drive `turnSettled` directly, so each branch is reached deterministically.
@Suite(.timeLimit(.minutes(1))) struct QueuedPromptSettleTests {
    /// A first turn held until `r1` exists, then "one"; later prompts answer "two", "three".
    private static let held = [
        "#await", FakeLine.initialize(), "#waitfile r1", FakeLine.text("one"), FakeLine.result("one"),
        "#await", FakeLine.text("two", messageID: "msg_2"), FakeLine.result("two"),
        "#await", FakeLine.text("three", messageID: "msg_3"), FakeLine.result("three"),
    ]

    private static func sentPrompts(_ fake: FakeClaude) -> [String] {
        fake.userLines().compactMap { line in
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let message = object["message"] as? [String: Any] else { return nil }
            return message["content"] as? String
        }
    }

    private static func queued(_ texts: [String], paused: Bool = false) -> PromptQueue {
        PromptQueue(items: texts.enumerated().map { QueuedPrompt(id: "q\($0.offset)", text: $0.element, queuedAt: ManagerFixture.now) }, paused: paused)
    }

    private func fixture(missingBinary: Bool = false) async throws -> (ManagerFixture, Session, AgentID) {
        let f = try await ManagerFixture.make(recordTurns: true)
        let session = try await f.rootSession()
        // After the create, which refuses a provider that can't run.
        if missingBinary {
            try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: "/nonexistent/claude")
        }
        return (f, session, session.agents[0].id)
    }

    // Important 1: the turn ends (and settles, finding nothing queued) between `deliver` seeing it run and the prompt joining
    // the queue. The prompt must start at once, never stay queued beside an idle agent.
    @Test(.timeLimit(.minutes(1)))
    func aPromptQueuedJustAsTheTurnEndsStartsAtOnce() async throws {
        let (f, session, agent) = try await fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.held)
        let settles = SettleCounter()
        await settles.install(on: f)
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "one"))
        #expect(await TerminalProbe.eventually { Self.sentPrompts(f.fake) == ["one"] })
        let fake = f.fake
        await f.manager.setAfterTurnCheckForTesting {
            try? fake.touch("r1")
            _ = await TerminalProbe.eventually { await settles.count >= 1 }
        }
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "two"))
        await f.manager.setAfterTurnCheckForTesting(nil)
        // The first turn's settle ran (and left) before "two" was queued.
        #expect(await settles.count >= 1)
        #expect(await TerminalProbe.eventually { Self.sentPrompts(f.fake) == ["one", "two"] })
        #expect(await f.agents.queue(of: agent, in: session) == PromptQueue())
        await f.agents.setTurnSettledHandler(nil)
        await f.agents.stop([agent])
    }

    // Important 2: a settle that finds a newer turn running leaves it alone, and a Send now armed for that turn stays armed.
    @Test(.timeLimit(.minutes(1)))
    func aLateSettleDuringANewerTurnDispatchesNothingAndKeepsSendNowArmed() async throws {
        let (f, session, agent) = try await fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.held)
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "one"))
        #expect(await TerminalProbe.eventually { Self.sentPrompts(f.fake) == ["one"] })
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "two"))
        await f.manager.armSendNowForTesting(agent)
        await f.manager.turnSettled(agent, session: session.id, succeeded: true)
        #expect(await f.agents.queue(of: agent, in: session).items.map(\.text) == ["two"])
        #expect(await f.agents.queue(of: agent, in: session).paused == false)
        #expect(await f.manager.sendNowArmed[agent] != nil)
        #expect(Self.sentPrompts(f.fake) == ["one"])
        await f.agents.setTurnSettledHandler(nil)
        await f.agents.stop([agent])
    }

    // #1161: an interrupted turn's settle that only gets the guard once a newer turn has started and ended (the declining
    // prompt dispatched it itself) leaves the queue to that turn's settle: it neither pauses it nor starts anything.
    @Test(.timeLimit(.minutes(1)))
    func aLateSettleAfterANewerTurnEndedLeavesTheQueueRunning() async throws {
        let (f, session, agent) = try await fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(FakeLine.textTurn(reply: "one"))
        let settles = SettleCounter()
        await settles.install(on: f)
        try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "one"))
        #expect(await TerminalProbe.eventually { await settles.count >= 1 })
        #expect(await f.agents.turnsStarted(agent) == 1)
        await f.agents.mutateQueue(agent, in: session) { $0 = Self.queued(["later"]) }
        // A settle of the turn before "one" (its count 0) comes last.
        await f.manager.turnSettled(agent, session: session.id, succeeded: false, turn: 0)
        #expect(await f.agents.queue(of: agent, in: session) == Self.queued(["later"]))
        #expect(Self.sentPrompts(f.fake) == ["one"])
        // The current turn's own unsuccessful settle still pauses it.
        await f.manager.turnSettled(agent, session: session.id, succeeded: false, turn: 1)
        #expect(await f.agents.queue(of: agent, in: session) == Self.queued(["later"], paused: true))
        await f.agents.setTurnSettledHandler(nil)
        await f.agents.stop([agent])
    }

    // Important 2: an archived session clears an armed Send now and starts nothing.
    @Test(.timeLimit(.minutes(1)))
    func aSettleOfAnArchivedSessionClearsSendNow() async throws {
        let (f, session, agent) = try await fixture()
        defer { f.temp.remove() }
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        await f.manager.armSendNowForTesting(agent)
        await f.manager.turnSettled(agent, session: session.id, succeeded: true)
        #expect(await f.manager.sendNowArmed.isEmpty)
        #expect(f.fake.launches().isEmpty)
    }

    // Important 2: a session archived while the settle waited for its guard: the flag clears, nothing starts.
    @Test(.timeLimit(.minutes(1)))
    func aSessionArchivedWhileTheSettleWaitsStartsNothing() async throws {
        let (f, session, agent) = try await fixture()
        defer { f.temp.remove() }
        await f.agents.mutateQueue(agent, in: session) { $0 = Self.queued(["later"]) }
        await f.manager.armSendNowForTesting(agent)
        try await f.manager.beginOperation(on: session.id)
        let manager = f.manager
        let settle = Task { await manager.turnSettled(agent, session: session.id, succeeded: true) }
        #expect(await TerminalProbe.eventually { await manager.operationWaiterCount(session.id) == 1 })
        try await f.store.updateSession(session.id) { $0.status = .archived }
        await f.manager.endOperation(on: session.id)
        await settle.value
        #expect(await f.manager.sendNowArmed.isEmpty)
        #expect(f.fake.launches().isEmpty)
        #expect(await f.agents.queue(of: agent, in: session).items.map(\.text) == ["later"])
    }

    // Important 2: shutting down clears the flag and starts nothing.
    @Test(.timeLimit(.minutes(1)))
    func aSettleDuringShutdownStartsNothing() async throws {
        let (f, session, agent) = try await fixture()
        defer { f.temp.remove() }
        await f.agents.mutateQueue(agent, in: session) { $0 = Self.queued(["later"]) }
        await f.manager.armSendNowForTesting(agent)
        await f.manager.beginShutdown()
        await f.manager.turnSettled(agent, session: session.id, succeeded: true)
        #expect(await f.manager.sendNowArmed.isEmpty)
        #expect(f.fake.launches().isEmpty)
        #expect(await f.agents.queue(of: agent, in: session) == Self.queued(["later"]))
    }

    // Important 2: an armed Send now whose prompt was taken meanwhile: the flag clears and nothing starts.
    @Test(.timeLimit(.minutes(1)))
    func anArmedSendNowWithAnEmptyQueueClearsAndStartsNothing() async throws {
        let (f, session, agent) = try await fixture()
        defer { f.temp.remove() }
        await f.manager.armSendNowForTesting(agent)
        await f.manager.turnSettled(agent, session: session.id, succeeded: false)
        #expect(await f.manager.sendNowArmed.isEmpty)
        #expect(f.fake.launches().isEmpty)
        #expect(await f.agents.queue(of: agent, in: session) == PromptQueue())
    }

    // Spec: a workspace found missing pauses the queue; nothing is launched or recorded.
    @Test(.timeLimit(.minutes(1)))
    func aSettleInAMissingWorkspacePausesTheQueue() async throws {
        let (f, session, agent) = try await fixture()
        defer { f.temp.remove() }
        await f.agents.mutateQueue(agent, in: session) { $0 = Self.queued(["later"]) }
        await f.manager.armSendNowForTesting(agent)
        try await f.store.updateSession(session.id) { $0.status = .missing }
        await f.manager.turnSettled(agent, session: session.id, succeeded: true)
        #expect(await f.agents.queue(of: agent, in: session) == Self.queued(["later"], paused: true))
        #expect(await f.manager.sendNowArmed.isEmpty)
        #expect(f.fake.launches().isEmpty)
        #expect(await f.store.session(session.id)?.agents[0].lastExit == nil)
    }

    // Minor 2: a successful end whose dispatch can't launch puts the head back and pauses.
    @Test(.timeLimit(.minutes(1)))
    func aSettleWhoseDispatchCannotLaunchPutsTheHeadBackAndPauses() async throws {
        let (f, session, agent) = try await fixture(missingBinary: true)
        defer { f.temp.remove() }
        await f.agents.mutateQueue(agent, in: session) { $0 = Self.queued(["later", "next"]) }
        await f.manager.turnSettled(agent, session: session.id, succeeded: true)
        #expect(await f.agents.queue(of: agent, in: session) == Self.queued(["later", "next"], paused: true))
        #expect(await f.store.session(session.id)?.agents[0].lastExit?.reason == .launchFailed)
        #expect(await f.agents.conversation(of: agent).items.isEmpty)
    }

    // Minor 3: only a turn's end, or an exit that ended a running turn, settles; an idle exit never does.
    @Test(.timeLimit(.minutes(1)))
    func onlyATurnsEndOrAnExitMidTurnSettles() async throws {
        let (f, _, agent) = try await fixture()
        defer { f.temp.remove() }
        let agents = f.agents
        #expect(await agents.settlement(of: .exited(nil), agent: agent) == nil)
        #expect(await agents.settlement(of: .turnStarted, agent: agent) == nil)
        #expect(await agents.settlement(of: .exited(nil), agent: agent) == false)
        #expect(await agents.settlement(of: .exited(nil), agent: agent) == nil)
        #expect(await agents.settlement(of: .turnStarted, agent: agent) == nil)
        #expect(await agents.settlement(of: .turnEnded(succeeded: true), agent: agent) == true)
        #expect(await agents.settlement(of: .exited(nil), agent: agent) == nil)
        #expect(await agents.settlement(of: .turnStarted, agent: agent) == nil)
        #expect(await agents.settlement(of: .turnEnded(succeeded: false), agent: agent) == false)
    }

    // Concern 1: a prompt arriving while a queued dispatch holds the guard waits for it and queues, never `sessionBusy`.
    @Test(.timeLimit(.minutes(1)))
    func aPromptDuringAQueuedDispatchQueuesInsteadOfBeingRefused() async throws {
        let (f, session, agent) = try await fixture()
        defer { f.temp.remove() }
        try f.fake.enqueue(Self.held)
        await f.agents.mutateQueue(agent, in: session) { $0 = Self.queued(["one"]) }
        let manager = f.manager
        let prompt = PromptBox()
        // Inside the dispatch's launch, so under the guard the settle holds.
        await f.agents.setBeforeLaunchForTesting {
            await prompt.start { try await manager.prompt(AgentPromptParams(agentID: agent, text: "two")) }
            _ = await TerminalProbe.eventually { await manager.operationWaiterCount(session.id) == 1 }
        }
        await f.manager.turnSettled(agent, session: session.id, succeeded: true)
        await f.agents.setBeforeLaunchForTesting(nil)
        try await prompt.value()
        #expect(await f.agents.queue(of: agent, in: session).items.map(\.text) == ["two"])
        #expect(await TerminalProbe.eventually { Self.sentPrompts(f.fake) == ["one"] })
        await f.agents.setTurnSettledHandler(nil)
        await f.agents.stop([agent])
    }

    // Concern 1: with prompts queued a prompt waits out any guard holder; with none, another operation still refuses it.
    @Test(.timeLimit(.minutes(1)))
    func aPromptWaitsForTheGuardOnlyWhenItWouldQueue() async throws {
        let (f, session, agent) = try await fixture(missingBinary: true)
        defer { f.temp.remove() }
        try await f.manager.beginOperation(on: session.id)
        let refused = await #expect(throws: ProtocolError.self) {
            try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "busy"))
        }
        #expect(refused?.code == .sessionBusy)
        await f.agents.mutateQueue(agent, in: session) { $0 = Self.queued(["later"], paused: true) }
        let manager = f.manager
        let waiting = Task { try await manager.prompt(AgentPromptParams(agentID: agent, text: "newer")) }
        #expect(await TerminalProbe.eventually { await manager.operationWaiterCount(session.id) == 1 })
        await f.manager.endOperation(on: session.id)
        // It joined the queue and tried the head, which can't launch here: the prompt fails with that error and leaves the
        // queue again, the head waits paused.
        let failed = await #expect(throws: ProtocolError.self) { try await waiting.value }
        #expect(failed?.code == .launchFailed)
        #expect(await f.agents.queue(of: agent, in: session).items.map(\.text) == ["later"])
        #expect(await f.agents.queue(of: agent, in: session).paused)
    }
}

/// A prompt started from inside a hook, awaited later.
/// A prompt started from inside a test hook, awaited later (also `IdleCompactionTests`).
actor PromptBox {
    private var task: Task<Void, any Error>?

    func start(_ body: @escaping @Sendable () async throws -> Void) { task = Task { try await body() } }

    func value() async throws {
        guard let task else {
            Issue.record("the prompt never started")
            return
        }
        try await task.value
    }
}
