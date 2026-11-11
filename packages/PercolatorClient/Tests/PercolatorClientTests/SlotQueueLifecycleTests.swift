import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Back-off, `isLive`, `stop()`/`start()` interleavings and the weakly held queue.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SlotQueueLifecycleTests {
    typealias T = SlotStatusTests

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0 ..< 500 where !condition() { do { try await Task.sleep(for: .milliseconds(10)) } catch { break } }
    }

    @Test(.timeLimit(.minutes(1))) func backOffEscalatesResetsAfterASuccessfulFollowAndStopDuringItReturns() async {
        let source = FakeSlotSource()
        let delays = Mutex<[Duration]>([])
        let backoff = Backoff.standard
        let (first, firstContinuation) = AsyncStream.makeStream(of: SlotSnapshot.self)
        source.enqueue(.networkFailure)
        source.enqueue(.networkFailure)
        source.enqueue(.networkFailure)
        source.enqueue(.stream(SlotQueueTests.snap(1), first))
        // Failures after the stream ends: the queue answers nothing more, so they fail.
        let queue = SlotQueue(source: { source }, backoff: backoff, sleep: { delay in
            let count = delays.withLock { $0.append(delay); return $0.count }
            if count >= 5 { try await Task.sleep(for: .seconds(3600)) } // parked: cancelled by stop()
        })
        queue.start()
        await waitUntil { queue.isLive }
        #expect(queue.isLive)
        firstContinuation.finish()
        await waitUntil { delays.withLock { $0.count } >= 5 }
        #expect(delays.withLock { $0 } == [1, 2, 3, 1, 2].map { backoff.delay(forAttempt: $0) })
        #expect(!queue.isLive)
        #expect(queue.snapshot == .empty)
        await queue.stop() // returns although the loop is parked in its back-off
    }

    @Test(.timeLimit(.minutes(1))) func isLiveFollowsTheStream() async {
        let source = FakeSlotSource()
        let (events, continuation) = AsyncStream.makeStream(of: SlotSnapshot.self)
        source.enqueue(.stream(SlotQueueTests.snap(3), events))
        let queue = SlotQueue(source: { source }, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        #expect(!queue.isLive)
        queue.start()
        await waitUntil { queue.isLive }
        #expect(queue.snapshot.revision == 3)
        continuation.finish()
        await waitUntil { !queue.isLive }
        #expect(!queue.isLive && queue.snapshot == .empty)
        await queue.stop()
    }

    @Test(.timeLimit(.minutes(1))) func startDuringStopKeepsTheNewFollowAndConcurrentStopsUnfollowOnce() async {
        let source = FakeSlotSource()
        let (first, firstContinuation) = AsyncStream.makeStream(of: SlotSnapshot.self)
        let (second, secondContinuation) = AsyncStream.makeStream(of: SlotSnapshot.self)
        source.enqueue(.stream(SlotQueueTests.snap(1), first))
        source.enqueue(.stream(SlotQueueTests.snap(2), second))
        let queue = SlotQueue(source: { source }, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        queue.start()
        await waitUntil { queue.snapshot.revision == 1 }

        async let stopped: Void = queue.stop()
        async let alsoStopped: Void = queue.stop()
        _ = await (stopped, alsoStopped)
        #expect(source.unfollows == 1)

        queue.start()
        await waitUntil { queue.snapshot.revision == 2 }
        #expect(queue.isLive)
        firstContinuation.finish()
        secondContinuation.finish()
        await queue.stop()
    }

    @Test(.timeLimit(.minutes(1))) func startWhileStopIsAwaitingWins() async {
        let source = FakeSlotSource()
        let (first, firstContinuation) = AsyncStream.makeStream(of: SlotSnapshot.self)
        let (second, secondContinuation) = AsyncStream.makeStream(of: SlotSnapshot.self)
        source.enqueue(.stream(SlotQueueTests.snap(1), first))
        source.enqueue(.stream(SlotQueueTests.snap(2), second))
        let queue = SlotQueue(source: { source }, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        queue.start()
        await waitUntil { queue.snapshot.revision == 1 }
        let stopping = Task { await queue.stop() }
        await Task.yield() // stop() has cleared the task and is awaiting the cancelled loop
        queue.start()
        await stopping.value
        await waitUntil { queue.snapshot.revision == 2 }
        #expect(queue.isLive)
        #expect(source.unfollows == 0)
        firstContinuation.finish()
        secondContinuation.finish()
        await queue.stop()
    }

    @Test(.timeLimit(.minutes(1))) func aQueueDroppedWithoutStopEndsItsLoop() async {
        let source = FakeSlotSource()
        let (events, continuation) = AsyncStream.makeStream(of: SlotSnapshot.self)
        source.enqueue(.stream(SlotQueueTests.snap(1), events))
        weak var weakQueue: SlotQueue?
        do {
            let queue = SlotQueue(source: { source }, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) })
            weakQueue = queue
            queue.start()
            await waitUntil { queue.isLive }
        }
        await waitUntil { weakQueue == nil }
        #expect(weakQueue == nil)
        continuation.yield(SlotQueueTests.snap(2)) // the loop notices the missing queue and ends
        continuation.finish()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(source.followCalls == 1)
    }
}
