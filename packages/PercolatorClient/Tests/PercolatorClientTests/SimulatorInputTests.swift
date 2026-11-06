import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorInputTests {
    final class Sent { var batches: [(seq: UInt64, events: [SimulatorTouch])] = [] }

    private func touch(_ phase: SimulatorTouch.Phase, _ x: Double = 0.5) -> SimulatorTouch { SimulatorTouch(phase: phase, x: x, y: 0.5, pointer: 0) }

    private func make(_ sent: Sent, clock: ManualClock) -> SimulatorInputQueue {
        let queue = SimulatorInputQueue(send: { seq, events in sent.batches.append((seq, events)) }, clock: clock)
        queue.isEnabled = true
        return queue
    }

    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    @Test func downAndUpGoAtOnceWithIncreasingSeq() async {
        let sent = Sent(), clock = ManualClock()
        let queue = make(sent, clock: clock)
        queue.submit(touch(.down))
        queue.submit(touch(.up))
        await settle()
        #expect(sent.batches.map(\.seq) == [1, 2])
        #expect(sent.batches.flatMap(\.events).map(\.phase) == [.down, .up])
        #expect(queue.lastSeq == 2)
    }

    @Test func movesCoalesceToTheNewestPerIntervalAndAnUpFlushesThePendingMoveFirst() async {
        let sent = Sent(), clock = ManualClock()
        let queue = make(sent, clock: clock)
        queue.submit(touch(.down))
        for x in stride(from: 0.1, through: 0.9, by: 0.1) { queue.submit(touch(.move, x)) }
        await settle()
        await clock.waitForSleepers()
        clock.advance(by: SimulatorInputQueue.moveInterval)
        await settle()
        let moves = sent.batches.flatMap(\.events).filter { $0.phase == .move }
        #expect(moves.count <= 2)
        #expect(abs((moves.last?.x ?? 0) - 0.9) < 0.0001)     // newest wins
        queue.submit(touch(.move, 0.95))
        queue.submit(touch(.up))
        await settle()
        #expect(sent.batches.last?.events.map(\.phase) == [.move, .up])
        #expect(abs((sent.batches.last?.events.first?.x ?? 0) - 0.95) < 0.0001)
    }

    @Test func noMoveIsSentBeforeTheIntervalEnds() async {
        let sent = Sent(), clock = ManualClock()
        let queue = make(sent, clock: clock)
        queue.submit(touch(.down))
        queue.submit(touch(.move, 0.2))
        await settle()
        #expect(sent.batches.flatMap(\.events).map(\.phase) == [.down])
        await clock.waitForSleepers()
        clock.advance(by: .milliseconds(15))
        await settle()
        #expect(sent.batches.count == 1)
        clock.advance(by: .milliseconds(1))
        await settle()
        #expect(sent.batches.flatMap(\.events).map(\.phase) == [.down, .move])
    }

    @Test func aResetRestartsSeqForTheNewConnection() async {
        let sent = Sent(), clock = ManualClock()
        let queue = make(sent, clock: clock)
        queue.submit(touch(.down)); queue.submit(touch(.up))
        await settle()
        queue.reset()
        queue.submit(touch(.down))
        await settle()
        #expect(sent.batches.map(\.seq) == [1, 2, 1])
    }

    @Test func aResetForgetsTheOpenTouchAndPendingMove() async {
        let sent = Sent(), clock = ManualClock()
        let queue = make(sent, clock: clock)
        queue.submit(touch(.down))
        queue.submit(touch(.move, 0.3))
        await settle()
        await clock.waitForSleepers()
        queue.reset()                                          // new connection: the old one's finger died with it
        clock.advance(by: SimulatorInputQueue.moveInterval)
        queue.submit(touch(.up))
        await settle()
        #expect(sent.batches.flatMap(\.events).map(\.phase) == [.down])
        #expect(!queue.hasOpenTouch)
    }

    @Test func disabledDropsNewGesturesButAnOpenTouchStillLifts() async {
        let sent = Sent(), clock = ManualClock()
        let queue = make(sent, clock: clock)
        queue.submit(touch(.down))
        queue.isEnabled = false                                 // fused / shutting down mid-gesture
        queue.submit(touch(.move, 0.7))
        queue.submit(touch(.up))
        queue.submit(touch(.down))
        queue.submit(touch(.up))
        await settle()
        #expect(sent.batches.flatMap(\.events).map(\.phase) == [.down, .up])
    }

    @Test func aGestureRefusedAtItsDownStaysDroppedOnceReEnabled() async {
        let sent = Sent(), clock = ManualClock()
        let queue = make(sent, clock: clock)
        queue.isEnabled = false
        queue.submit(touch(.down))
        queue.isEnabled = true
        queue.submit(touch(.move, 0.7))
        queue.submit(touch(.up))
        await settle()
        #expect(sent.batches.isEmpty)
        queue.submit(touch(.down))
        await settle()
        #expect(sent.batches.map(\.seq) == [1])
    }

    @Test func liftSendsAnUpAtTheLastPositionOnlyWhileATouchIsOpen() async {
        let sent = Sent(), clock = ManualClock()
        let queue = make(sent, clock: clock)
        queue.lift()
        await settle()
        #expect(sent.batches.isEmpty)
        queue.submit(touch(.down))
        queue.submit(touch(.move, 0.8))
        queue.isEnabled = false
        queue.lift()
        await queue.drain()
        #expect(sent.batches.flatMap(\.events).map(\.phase) == [.down, .up])
        #expect(abs((sent.batches.last?.events.last?.x ?? 0) - 0.5) < 0.0001)   // the last SENT position: the dropped move never reached the device
        #expect(!queue.hasOpenTouch)
    }

    @Test func sendsAreSerialisedInArrivalOrder() async {
        let gate = Gate()
        let sent = Sent()
        let queue = SimulatorInputQueue(send: { seq, _ in
            if seq == 1 { await gate.wait() }
            sent.batches.append((seq, []))
        }, clock: ManualClock())
        queue.isEnabled = true
        queue.submit(touch(.down))
        queue.submit(touch(.up))
        await settle()
        #expect(sent.batches.isEmpty)                                  // the second waits for the first
        gate.open()
        await queue.drain()
        #expect(sent.batches.map(\.seq) == [1, 2])
    }

    @Test func aBatchNeverExceedsTheDaemonsLimit() async {
        let sent = Sent(), clock = ManualClock()
        let queue = make(sent, clock: clock)
        for _ in 0..<200 { queue.submit(touch(.down)); queue.submit(touch(.up)) }
        await settle()
        #expect(sent.batches.allSatisfy { $0.events.count <= SimulatorInputQueue.maxBatch })
        #expect(sent.batches.flatMap(\.events).count == 400)
    }
}

/// A one-shot main-actor gate.
@MainActor private final class Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}
