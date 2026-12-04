import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// "Restart when idle" (#494, ADR 0006): what a drain waits for, what it holds, and how it ends.
@Suite(.timeLimit(.minutes(1))) struct DaemonDrainTests {
    private struct Rig {
        let f: ManagerFixture
        let session: Session
        let clock: ManualClock
        let drainer: DaemonDrainer
        /// Each stop the drainer asked for (`restart`).
        let stops: Locked<[Bool]>
        var agent: AgentID { session.agents[0].id }

        func prompt(_ text: String) async throws {
            try await f.manager.prompt(AgentPromptParams(agentID: agent, text: text))
        }

        /// The prompts Claude was sent, in order.
        func sentPrompts() -> [String] {
            f.fake.userLines().compactMap { line in
                guard let data = line.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let message = object["message"] as? [String: Any] else { return nil }
                return message["content"] as? String
            }
        }

        func blockerKinds() async -> [DrainBlocker.Kind] { await f.store.drain?.blockers.map(\.kind) ?? [] }

        /// One poll of the drain's loop.
        func tick() async {
            await clock.waitForSleepers(1)
            clock.advance(by: DaemonDrainer.defaultInterval)
        }

        /// One poll that finds a blocker, run to its end: the loop sleeps again. Without it the poll could still be
        /// reading blockers when the test ends the turn, see the drain idle and stop the daemon, and the next `tick`
        /// waited for a sleeper that never came (#677).
        func blockedTick() async {
            await tick()
            await clock.waitForSleepers(1)
        }
    }

    private func rig(_ steps: [String]) async throws -> Rig {
        let f = try await ManagerFixture.make(recordTurns: true)
        try f.fake.enqueue(steps)
        let clock = ManualClock()
        let stops = Locked<[Bool]>([])
        let drainer = DaemonDrainer(
            store: f.store, manager: f.manager, canStop: { true },
            stopDaemon: { restart in stops.withLock { $0.append(restart) }; return true }, clock: clock
        )
        return Rig(f: f, session: try await f.rootSession(), clock: clock, drainer: drainer, stops: stops)
    }

    private static let heldTurn = ["#await", FakeLine.initialize(), "#waitfile r1", FakeLine.text("one"), FakeLine.result("one"), "#await"]

    @Test func anIdleDaemonStopsAtOnce() async throws {
        let r = try await rig([])
        defer { r.f.temp.remove() }
        let drain = await r.drainer.begin(.quit)
        #expect(drain?.action == .quit)
        #expect(drain?.isIdle == true)
        #expect(r.stops.withLock { $0 } == [false])
        #expect(await r.drainer.isDraining == false)
        // Already stopping: a later ask changes nothing.
        #expect(await r.drainer.begin(.restart) == nil)
        #expect(r.stops.withLock { $0 } == [false])
    }

    @Test func aRunningTurnBlocksUntilItEndsThenTheDaemonRestartsOnce() async throws {
        let r = try await rig(Self.heldTurn)
        defer { r.f.temp.remove() }
        try await r.prompt("one")
        #expect(await TerminalProbe.eventually { r.sentPrompts() == ["one"] })
        let drain = await r.drainer.begin(.restart)
        #expect(drain?.blockers == [DrainBlocker(kind: .turn, sessionID: r.session.id, agentID: r.agent)])
        #expect(r.stops.withLock { $0 }.isEmpty)
        await r.blockedTick()
        #expect(r.stops.withLock { $0 }.isEmpty)
        try r.f.fake.touch("r1")
        #expect(await TerminalProbe.eventually { await !r.f.agents.isInTurn(r.agent) })
        await r.tick()
        #expect(await TerminalProbe.eventually { r.stops.withLock { $0 } == [true] })
        #expect(await r.f.store.drain?.isIdle == true)
        await r.f.agents.stop([r.agent])
    }

    @Test func aTurnWaitingOnThePersonDoesNotBlock() async throws {
        let r = try await rig([
            "#await", FakeLine.initialize(), FakeLine.toolUse(id: "t1", command: "ls"),
            FakeLine.permission(requestID: "q1", toolUseID: "t1", command: "ls"), "#await",
        ])
        defer { r.f.temp.remove() }
        try await r.prompt("list")
        #expect(await TerminalProbe.eventually { await r.f.store.session(r.session.id)?.agents.first?.pendingRequest != nil })
        let drain = await r.drainer.begin(.restart)
        #expect(drain?.isIdle == true)
        #expect(r.stops.withLock { $0 } == [true])
        await r.f.agents.stop([r.agent])
    }

    @Test func aBackgroundTaskBlocksAfterItsTurnEndedAndIsNamed() async throws {
        let r = try await rig([
            "#await", FakeLine.initialize(), FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "npm run dev"),
            FakeLine.result("started"), "#waitfile t1", FakeLine.taskUpdated(id: "b1", status: "completed", endMs: 1_792_000_005_000), "#await",
        ])
        defer { r.f.temp.remove() }
        try await r.prompt("serve")
        #expect(await TerminalProbe.eventually { await r.f.agents.conversation(of: r.agent).tasks.map(\.status) == [.running] })
        #expect(await TerminalProbe.eventually { await !r.f.agents.isInTurn(r.agent) })
        let drain = await r.drainer.begin(.restart)
        #expect(drain?.blockers == [DrainBlocker(kind: .task, sessionID: r.session.id, agentID: r.agent, title: "npm run dev")])
        try r.f.fake.touch("t1")
        #expect(await TerminalProbe.eventually { await r.f.agents.conversation(of: r.agent).tasks.map(\.status) == [.completed] })
        await r.tick()
        #expect(await TerminalProbe.eventually { r.stops.withLock { $0 } == [true] })
        await r.f.agents.stop([r.agent])
    }

    @Test func aPromptDuringADrainIsHeldThenSentWhenTheDrainIsCancelled() async throws {
        let r = try await rig(Self.heldTurn + [FakeLine.text("two", messageID: "msg_2"), FakeLine.result("two"), "#await"])
        defer { r.f.temp.remove() }
        let settles = SettleCounter()
        await settles.install(on: r.f)
        try await r.prompt("one")
        #expect(await TerminalProbe.eventually { r.sentPrompts() == ["one"] })
        await r.drainer.begin(.restart)
        try await r.prompt("two")
        #expect(await r.f.agents.queue(of: r.agent, in: r.session).items.map(\.text) == ["two"])
        // The turn ends successfully: the queue is held, not sent.
        try r.f.fake.touch("r1")
        #expect(await TerminalProbe.eventually { await settles.count == 1 })
        #expect(r.sentPrompts() == ["one"])
        #expect(await r.f.agents.queue(of: r.agent, in: r.session).paused == false)
        // The tick finds it idle and stops; a cancel before that would send it. Cancel instead of ticking.
        await r.drainer.cancel()
        #expect(await r.f.store.drain == nil)
        #expect(await TerminalProbe.eventually { r.sentPrompts() == ["one", "two"] })
        #expect(r.stops.withLock { $0 }.isEmpty)
        await r.f.agents.stop([r.agent])
    }

    @Test func anIdleCompactionDoesNotStartWhileDraining() async throws {
        let r = try await rig(Self.heldTurn)
        defer { r.f.temp.remove() }
        try await r.prompt("one")
        #expect(await TerminalProbe.eventually { r.sentPrompts() == ["one"] })
        await r.drainer.begin(.restart)
        #expect(await r.f.manager.idleCompact(r.agent) == .draining)
        await r.drainer.cancel()
        await r.f.agents.stop([r.agent])
    }

    @Test func theEndOfADrainStoresRunningQueuesToLoadRunning() async throws {
        let r = try await rig(Self.heldTurn)
        defer { r.f.temp.remove() }
        try await r.prompt("one")
        #expect(await TerminalProbe.eventually { r.sentPrompts() == ["one"] })
        await r.drainer.begin(.restart)
        try await r.prompt("two")
        // A stop now takes over: the held queue still loads running in the next daemon.
        #expect(await r.drainer.takeOver())
        let log = try #require(await r.f.agents.queueLog(for: r.session))
        let reloaded = log.read(r.agent)
        #expect(reloaded.items.map(\.text) == ["two"])
        #expect(reloaded.paused == false)
        // A prompt in the stop's last moments is written to load running too.
        try await r.prompt("three")
        #expect(log.read(r.agent).items.map(\.text) == ["two", "three"])
        #expect(log.read(r.agent).paused == false)
        await r.f.agents.stop([r.agent])
    }

    @Test func aSendNowDuringADrainMovesThePromptFirstButStartsNothing() async throws {
        let r = try await rig(Self.heldTurn)
        defer { r.f.temp.remove() }
        try await r.prompt("one")
        #expect(await TerminalProbe.eventually { r.sentPrompts() == ["one"] })
        await r.drainer.begin(.restart)
        try await r.prompt("two")
        try await r.prompt("three")
        let queued = await r.f.agents.queue(of: r.agent, in: r.session).items
        try await r.f.manager.queueSendNow(QueuedPromptTarget(agentID: r.agent, id: queued[1].id))
        #expect(await r.f.agents.queue(of: r.agent, in: r.session).items.map(\.text) == ["three", "two"])
        #expect(await r.f.agents.isInTurn(r.agent))
        #expect(r.sentPrompts() == ["one"])
        await r.drainer.takeOver()
        await r.f.agents.stop([r.agent])
    }

    @Test func aSessionAnOperationHoldsBlocksUntilItEnds() async throws {
        let r = try await rig([])
        defer { r.f.temp.remove() }
        // A prompt past `deliver`'s check, still starting its turn, holds its session's guard.
        try await r.f.manager.beginOperation(on: r.session.id)
        let drain = await r.drainer.begin(.restart)
        #expect(drain?.blockers == [DrainBlocker(kind: .turn, sessionID: r.session.id)])
        await r.f.manager.endOperation(on: r.session.id)
        await r.tick()
        #expect(await TerminalProbe.eventually { r.stops.withLock { $0 } == [true] })
    }

    // MARK: Not holding new work (#1248)

    private static let twoHeldTurns = heldTurn + ["#waitfile r2", FakeLine.text("two", messageID: "msg_2"), FakeLine.result("two"), "#await"]

    @Test func aNonHoldingDrainLetsNewPromptsRunAndRestartsOnceAllIsIdle() async throws {
        let r = try await rig(Self.twoHeldTurns)
        defer { r.f.temp.remove() }
        try await r.prompt("one")
        #expect(await TerminalProbe.eventually { r.sentPrompts() == ["one"] })
        let drain = await r.drainer.begin(.restart, holds: false)
        #expect(drain?.holdsNewWork == false)
        #expect(await r.f.manager.draining == false)
        try await r.prompt("two")
        try r.f.fake.touch("r1")
        // Not held: the queued prompt goes as soon as the first turn ends.
        #expect(await TerminalProbe.eventually { r.sentPrompts() == ["one", "two"] })
        await r.blockedTick()
        #expect(r.stops.withLock { $0 }.isEmpty)
        try r.f.fake.touch("r2")
        #expect(await TerminalProbe.eventually { await !r.f.agents.isInTurn(r.agent) })
        await r.tick()
        #expect(await TerminalProbe.eventually { r.stops.withLock { $0 } == [true] })
        // The stop held what came after it: the next daemon sends it.
        #expect(await r.f.manager.draining)
        await r.f.agents.stop([r.agent])
    }

    @Test func theHoldFlagRetargetsARunningDrainBothWays() async throws {
        let r = try await rig(Self.twoHeldTurns)
        defer { r.f.temp.remove() }
        let settles = SettleCounter()
        await settles.install(on: r.f)
        try await r.prompt("one")
        #expect(await TerminalProbe.eventually { r.sentPrompts() == ["one"] })
        await r.drainer.begin(.restart, holds: false)
        try await r.prompt("two")
        let held = await r.drainer.begin(.restart, holds: true)
        #expect(held?.holdsNewWork == true)
        #expect(await r.f.manager.draining)
        #expect(await r.f.store.drain?.holdsNewWork == true)
        try r.f.fake.touch("r1")
        #expect(await TerminalProbe.eventually { await settles.count == 1 })
        #expect(r.sentPrompts() == ["one"])
        // Released: the held prompt goes on, the drain keeps waiting.
        let released = await r.drainer.begin(.restart, holds: false)
        #expect(released?.holdsNewWork == false)
        #expect(await r.f.manager.draining == false)
        #expect(await TerminalProbe.eventually { r.sentPrompts() == ["one", "two"] })
        #expect(await r.drainer.isDraining)
        #expect(r.stops.withLock { $0 }.isEmpty)
        await r.drainer.takeOver()
        await r.f.agents.stop([r.agent])
    }

    @Test func workThatStartsDuringTheFinalCheckCancelsTheStopAndReleasesTheHold() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let clock = ManualClock()
        let stops = Locked<[Bool]>([])
        let heldDuringCheck = Locked<[Bool]>([])
        let publishedIdle = Locked<[Bool]>([])
        let drainer = DaemonDrainer(
            store: f.store, manager: f.manager, canStop: { true },
            stopDaemon: { restart in stops.withLock { $0.append(restart) }; return true }, clock: clock,
            beforeFinalCheck: {
                // A prompt got past `deliver`'s check just before the hold: its session's guard blocks.
                let draining = await f.manager.draining
                // The unconfirmed idle reading is never published (clients would read "about to stop").
                let idle = await f.store.drain?.isIdle == true
                publishedIdle.withLock { $0.append(idle) }
                let first = heldDuringCheck.withLock { $0.append(draining); return $0.count == 1 }
                if first { try? await f.manager.beginOperation(on: session.id) }
            }
        )
        let drain = await drainer.begin(.restart, holds: false)
        #expect(heldDuringCheck.withLock { $0 } == [true])
        #expect(publishedIdle.withLock { $0 } == [false])
        #expect(stops.withLock { $0 }.isEmpty)
        #expect(drain?.blockers == [DrainBlocker(kind: .turn, sessionID: session.id)])
        #expect(await f.manager.draining == false)
        #expect(await drainer.isDraining)
        await f.manager.endOperation(on: session.id)
        await clock.waitForSleepers(1)
        clock.advance(by: DaemonDrainer.defaultInterval)
        #expect(await TerminalProbe.eventually { stops.withLock { $0 } == [true] })
        #expect(heldDuringCheck.withLock { $0 } == [true, true])
        #expect(publishedIdle.withLock { $0 } == [false, false])
        #expect(await f.store.drain?.isIdle == true)
    }

    @Test func aStopNowDuringANonHoldingDrainHoldsWhatComesAfter() async throws {
        let r = try await rig(Self.heldTurn)
        defer { r.f.temp.remove() }
        try await r.prompt("one")
        #expect(await TerminalProbe.eventually { r.sentPrompts() == ["one"] })
        await r.drainer.begin(.restart, holds: false)
        #expect(await r.f.manager.draining == false)
        #expect(await r.drainer.takeOver())
        #expect(await r.f.manager.draining)
        await r.f.agents.stop([r.agent])
    }

    @Test func aDrainPublishesWhetherItHolds() async throws {
        let r = try await rig(Self.heldTurn)
        defer { r.f.temp.remove() }
        try await r.prompt("one")
        #expect(await TerminalProbe.eventually { r.sentPrompts() == ["one"] })
        #expect(await r.drainer.begin(.restart)?.holdsNewWork == true)
        #expect(await r.f.store.drain?.holdsNewWork == true)
        await r.drainer.cancel()
        #expect(await r.f.manager.draining == false)
        await r.f.agents.stop([r.agent])
    }

    @Test func aDaemonThatCantStopByRequestRefusesDrains() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let drainer = DaemonDrainer(store: f.store, manager: f.manager, canStop: { false }, stopDaemon: { _ in nil })
        #expect(await drainer.begin(.restart) == nil)
        #expect(await f.manager.draining == false)
        #expect(await f.store.drain == nil)
    }
}
