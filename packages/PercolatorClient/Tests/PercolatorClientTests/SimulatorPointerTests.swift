import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorPointerTests {
    /// Answers each batch when told to.
    @MainActor final class Daemon {
        var batches: [[SimulatorPointerEvent]] = []
        var failures = 0
        private var waiting: [CheckedContinuation<Bool, Never>] = []
        func take(_ events: [SimulatorPointerEvent]) async -> Bool {
            batches.append(events)
            return await withCheckedContinuation { waiting.append($0) }
        }
        func answer(_ taken: Bool) { waiting.removeFirst().resume(returning: taken) }
        var isAsked: Bool { !waiting.isEmpty }
    }

    private func make() -> (SimulatorPointerQueue, Daemon) {
        let daemon = Daemon()
        return (SimulatorPointerQueue(send: { await daemon.take($0) }, onFailure: { daemon.failures += 1 }), daemon)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        while !condition(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private func answerNext(_ daemon: Daemon, _ taken: Bool = true) async {
        await waitUntil { daemon.isAsked }
        if daemon.isAsked { daemon.answer(taken) }
    }

    @Test func oneBatchAtATimeKeepsTheNewestMoveAndAddsScrollsUp() async {
        let (queue, daemon) = make()
        queue.submit(.begin)
        await waitUntil { daemon.isAsked }
        for step in 1...3 { queue.submit(.move(x: Double(step) / 10, y: 0.5)) }
        queue.submit(.buttons(1))
        queue.submit(.move(x: 0.4, y: 0))
        queue.submit(.scroll(dx: 0, dy: 1)); queue.submit(.scroll(dx: 0, dy: 2))
        #expect(daemon.batches.count == 1)
        await answerNext(daemon)
        await answerNext(daemon)
        await queue.drain()
        #expect(daemon.batches == [[.begin], [.move(x: 0.3, y: 0.5), .buttons(1), .move(x: 0.4, y: 0), .scroll(dx: 0, dy: 3)]])
    }

    @Test func theFirstEventBeginsAndAnEndWithoutAPointerIsNothing() async {
        let (queue, daemon) = make()
        queue.submit(.end)
        await queue.drain()
        #expect(daemon.batches.isEmpty)
        queue.submit(.move(x: 0.1, y: 0.1))
        await answerNext(daemon)
        await queue.drain()
        #expect(daemon.batches == [[.begin, .move(x: 0.1, y: 0.1)]])
    }

    /// A finger scroll's start and end must arrive; a wheel's steps never join a finger's.
    @Test func scrollsAddUpWithinTheirPhaseOnly() async {
        let (queue, daemon) = make()
        queue.submit(.begin)
        await waitUntil { daemon.isAsked }
        let phases: [SimulatorPointerEvent.ScrollPhase?] = [.began, .changed, .changed, .ended, .ended, nil, nil, .changed]
        for phase in phases { queue.submit(.scroll(dx: 1, dy: 2, phase: phase)) }
        await answerNext(daemon)
        await answerNext(daemon)
        await queue.drain()
        #expect(daemon.batches.last == [
            .scroll(dx: 1, dy: 2, phase: .began), .scroll(dx: 2, dy: 4, phase: .changed), .scroll(dx: 1, dy: 2, phase: .ended),
            .scroll(dx: 1, dy: 2, phase: .ended), .scroll(dx: 2, dy: 4), .scroll(dx: 1, dy: 2, phase: .changed),
        ])
    }

    @Test func aBatchNeverExceedsTheDaemonsLimit() async {
        let (queue, daemon) = make()
        queue.submit(.begin)
        await waitUntil { daemon.isAsked }
        for index in 0..<70 { queue.submit(.buttons(index % 2)) }
        for _ in 0..<3 { await answerNext(daemon) }
        await queue.drain()
        #expect(daemon.batches.map(\.count) == [1, 64, 6])
    }

    @Test func aSumNeverPassesWhatTheDaemonTakes() async {
        let (queue, daemon) = make()
        queue.submit(.begin)
        await waitUntil { daemon.isAsked }
        for _ in 0..<3 { queue.submit(.scroll(dx: 0, dy: -4000)) }
        await answerNext(daemon)
        await answerNext(daemon)
        await queue.drain()
        #expect(daemon.batches.last == [.scroll(dx: 0, dy: -8000), .scroll(dx: 0, dy: -4000)])
    }

    @Test func aFailureDropsTheRestAndIsReportedOnce() async {
        let (queue, daemon) = make()
        queue.submit(.begin)
        await waitUntil { daemon.isAsked }
        queue.submit(.move(x: 0.1, y: 0.1))
        await answerNext(daemon, false)
        await queue.drain()
        #expect(daemon.batches.count == 1 && daemon.failures == 1 && !queue.isActive)
        queue.submit(.end)
        await queue.drain()
        #expect(daemon.batches.count == 1)
    }

    /// The view hears of the loss a moment later: a move in between must not take the pointer back from its new owner.
    @Test func aLostPointerComesBackOnlyWithABegin() async {
        let (queue, daemon) = make()
        queue.submit(.begin)
        await answerNext(daemon, false)
        await queue.drain()
        queue.submit(.move(x: 0.1, y: 0.1)); queue.submit(.buttons(1))
        await queue.drain()
        #expect(daemon.batches == [[.begin]])
        queue.submit(.end); queue.submit(.begin)
        await answerNext(daemon)
        await queue.drain()
        #expect(daemon.batches == [[.begin], [.begin]] && queue.isActive)
    }

    /// Turned off and on again while the failing batch was out: the new pointer lives on.
    @Test func aFailureKeepsANewerBegin() async {
        let (queue, daemon) = make()
        queue.submit(.begin)
        await waitUntil { daemon.isAsked }
        queue.submit(.end); queue.submit(.begin); queue.submit(.move(x: 0.1, y: 0.1))
        await answerNext(daemon, false)
        await answerNext(daemon)
        await queue.drain()
        #expect(daemon.batches.last == [.begin, .move(x: 0.1, y: 0.1)])
        #expect(daemon.failures == 0 && queue.isActive)
    }

    /// The old connection's hold took the pointer with it: its late answer changes nothing, and the next event begins anew.
    @Test func aResetForgetsThePointerAndIgnoresTheOldAnswer() async {
        let (queue, daemon) = make()
        queue.submit(.begin)
        await waitUntil { daemon.isAsked }
        queue.reset()
        #expect(!queue.isActive)
        queue.submit(.move(x: 0.1, y: 0.1))
        await answerNext(daemon, false)
        await answerNext(daemon)
        await queue.drain()
        #expect(daemon.batches.last == [.begin, .move(x: 0.1, y: 0.1)])
        #expect(queue.isActive && daemon.failures == 0)
    }

    // MARK: Session

    private func state(_ capabilities: [String]) -> SimulatorState {
        SimulatorState(sessionID: SimulatorSessionTests.session,
                       devices: [SimulatorDevice(udid: SimulatorSessionTests.udid, name: "iPad", runtime: "iOS 27.0", state: .booted, isAvailable: true)],
                       attached: [SimulatorDeviceState(udid: SimulatorSessionTests.udid, status: .running, capabilities: capabilities)])
    }

    private func live(_ source: FakeSimulatorSource, _ capabilities: [String]) async
        -> (SimulatorSession, AsyncStream<SimulatorState>.Continuation) {
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        let session = SimulatorSession(key: SimulatorKey(session: SimulatorSessionTests.session, udid: SimulatorSessionTests.udid),
                                       source: { source }, backoff: .standard, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) }, topic: nil)
        session.start()
        feed.yield(state(capabilities))
        await waitUntil { session.canSendInput }
        return (session, feed)
    }

    private func pointed(_ source: FakeSimulatorSource) -> [SimulatorPointerEvent] {
        source.requests.flatMap { request -> [SimulatorPointerEvent] in if case .simulatorPointer(let params) = request { params.events } else { [] } }
    }

    @Test func onlyADeviceWithAPointerTakesEvents() async {
        let source = FakeSimulatorSource()
        let (session, feed) = await live(source, ["hid"])
        #expect(!session.canPoint)
        session.send(SimulatorPointerEvent.begin)
        session.send(SimulatorPointerEvent.move(x: 0.1, y: 0.1))
        feed.yield(state(["hid", "pointer"]))
        await waitUntil { session.canPoint }
        #expect(pointed(source).isEmpty)
        session.send(SimulatorPointerEvent.begin)
        await waitUntil { pointed(source) == [.begin] }
        await session.stop()
    }

    @Test func stoppingEndsThePointerBeforeTheDetach() async {
        let source = FakeSimulatorSource()
        let (session, _) = await live(source, ["hid", "pointer"])
        session.send(SimulatorPointerEvent.begin)
        session.send(SimulatorPointerEvent.buttons(1))
        await session.stop()
        #expect(pointed(source) == [.begin, .buttons(1), .end])
        let methods = source.methods
        #expect((methods.lastIndex(of: "simulator.pointer") ?? .max) < (methods.firstIndex(of: "simulator.detach") ?? -1))
        #expect(session.pointerFailures == 0)
        session.send(SimulatorPointerEvent.begin)
        #expect(pointed(source).count == 3)
    }

    /// A worker that never answers holds the tab's closing up only for the limit.
    @Test func aHungBatchDoesNotHoldUpTheDetach() async {
        let clock = ManualClock(), source = FakeSimulatorSource()
        let (events, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        source.enqueueFollow(.stream(events))
        source.gate("simulator.pointer")
        let session = SimulatorSession(key: SimulatorKey(session: SimulatorSessionTests.session, udid: SimulatorSessionTests.udid),
                                       source: { source }, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) },
                                       attachWaitLimit: .seconds(5), clock: clock)
        session.start()
        feed.yield(state(["hid", "pointer"]))
        await waitUntil { session.canPoint }
        session.send(SimulatorPointerEvent.begin)
        await waitUntil { source.methods.contains("simulator.pointer") }
        let stopping = Task { await session.stop() }
        await clock.waitForSleepers()
        #expect(!source.methods.contains("simulator.detach"))
        clock.advance(by: .seconds(5))
        await stopping.value
        #expect(source.methods.last == "simulator.detach")
        source.open("simulator.pointer")
    }

    /// The state stream ended over a live connection: the daemon still holds the pointer, so the view's `end` must arrive.
    @Test func anEndBetweenLinksStillReachesTheDaemon() async {
        let source = FakeSimulatorSource()
        let (session, feed) = await live(source, ["hid", "pointer"])
        session.send(SimulatorPointerEvent.begin)
        await waitUntil { pointed(source) == [.begin] }
        source.enqueueFollow(.suspended)
        feed.finish()
        await waitUntil { source.followCalls == 2 }
        #expect(!session.canPoint)
        session.send(SimulatorPointerEvent.end)
        await waitUntil { pointed(source) == [.begin, .end] }
        #expect(pointed(source) == [.begin, .end])
        await session.stop()
    }

    @Test func aRefusedEventTellsTheView() async {
        let source = FakeSimulatorSource()
        source.answer("simulator.pointer", with: .failure(ProtocolError(code: .simulatorUnavailable, message: "taken")))
        let (session, _) = await live(source, ["hid", "pointer"])
        session.send(SimulatorPointerEvent.begin)
        await waitUntil { session.pointerFailures == 1 }
        #expect(session.pointerFailures == 1)
        await session.stop()
        #expect(session.pointerFailures == 1)
    }
}
