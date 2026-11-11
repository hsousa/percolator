import Foundation
import Testing
@testable import PercolatorSimWorkerKit

private let sample = Frame(width: 1, height: 1, bytesPerRow: 4, pixels: Data(repeating: 7, count: 4))

/// Blocks a capture on the queue until the test opens it; counts starts.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var started = 0
    var startedCount: Int { lock.withLock { started } }
    func enter() { lock.withLock { started += 1 }; semaphore.wait() }
    func open(_ times: Int = 1) { for _ in 0..<times { semaphore.signal() } }
}

private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<500 {
        if condition() { return true }
        do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
    }
    return condition()
}

@Suite(.timeLimit(.minutes(1))) struct FrameCaptureQueueTests {
    @Test func completionReturnsTheFrameAndReleasesTheSlot() async throws {
        let queue = FrameCaptureQueue(maxPending: 2)
        let frame = try await queue.nextFrame(timeout: .seconds(5)) { _ in sample }
        #expect(frame == sample)
        #expect(await eventually { queue.pending == 0 })
    }

    @Test func captureErrorsPropagate() async {
        let queue = FrameCaptureQueue(maxPending: 2)
        await #expect(throws: FrameError.unavailable("x")) {
            try await queue.nextFrame(timeout: .seconds(5)) { _ in throw FrameError.unavailable("x") }
        }
        #expect(await eventually { queue.pending == 0 })
    }

    @Test func timeoutWinsOverALateCompletionAndTheSlotIsHeldUntilTheCaptureEnds() async throws {
        let queue = FrameCaptureQueue(maxPending: 2)
        let gate = Gate()
        await #expect(throws: FrameError.timedOut) {
            try await queue.nextFrame(timeout: .milliseconds(50)) { _ in gate.enter(); return sample }
        }
        #expect(queue.pending == 1)
        gate.open()
        #expect(await eventually { queue.pending == 0 })
    }

    @Test func completionBeforeTheTimeoutWins() async throws {
        let queue = FrameCaptureQueue(maxPending: 2)
        let frame = try await queue.nextFrame(timeout: .milliseconds(200)) { _ in sample }
        try await Task.sleep(for: .milliseconds(300))
        #expect(frame == sample)
    }

    @Test func cancelBeforeTheCallFailsFastWithoutReserving() async {
        let queue = FrameCaptureQueue(maxPending: 1)
        let task = Task {
            try await Task.sleep(for: .seconds(60))
            return try await queue.nextFrame(timeout: .seconds(5)) { _ in sample }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(queue.pending == 0)
    }

    @Test func cancelWhileTheCaptureRunsEndsTheWaitAndTheCaptureStillReleases() async throws {
        let queue = FrameCaptureQueue(maxPending: 2)
        let gate = Gate()
        let task = Task { try await queue.nextFrame(timeout: .seconds(30)) { _ in gate.enter(); return sample } }
        #expect(await eventually { gate.startedCount == 1 })
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(queue.pending == 1)
        gate.open()
        #expect(await eventually { queue.pending == 0 })
    }

    @Test func busyAtTheLimitAndRecoversWhenAbandonedCapturesFinish() async throws {
        let queue = FrameCaptureQueue(maxPending: 2)
        let gate = Gate()
        for _ in 0..<2 {
            await #expect(throws: FrameError.timedOut) {
                try await queue.nextFrame(timeout: .milliseconds(30)) { _ in gate.enter(); return sample }
            }
        }
        #expect(queue.pending == 2)
        await #expect(throws: FrameError.busy) { try await queue.nextFrame(timeout: .seconds(1)) { _ in sample } }
        #expect(queue.pending == 2)
        gate.open(2)
        #expect(await eventually { queue.pending == 0 })
        #expect(try await queue.nextFrame(timeout: .seconds(5)) { _ in sample } == sample)
    }

    @Test func aCaptureQueuedBehindAnAbandonedOneNeverRunsForItsGoneCaller() async throws {
        let queue = FrameCaptureQueue(maxPending: 2)
        let gate = Gate()
        let ran = LockedCounter()
        await #expect(throws: FrameError.timedOut) {
            try await queue.nextFrame(timeout: .milliseconds(30)) { _ in gate.enter(); return sample }
        }
        // Queued behind the blocked first capture; its caller times out while it waits.
        await #expect(throws: FrameError.timedOut) {
            try await queue.nextFrame(timeout: .milliseconds(30)) { _ in _ = ran.next(); return sample }
        }
        gate.open()
        #expect(await eventually { queue.pending == 0 })
        #expect(ran.value == 0)
    }
}

@Suite(.timeLimit(.minutes(1))) struct ResumeOnceTests {
    @Test func firstResumeWinsLaterOnesAreDropped() async throws {
        let once = ResumeOnce<Int>()
        let value = try await withCheckedThrowingContinuation { continuation in
            once.install(continuation)
            once.resume(.success(1))
            once.resume(.success(2))
            once.resume(.failure(FrameError.timedOut))
        }
        #expect(value == 1)
        #expect(once.isResolved)
    }

    @Test func aResumeBeforeInstallIsDeliveredOnInstall() async throws {
        let once = ResumeOnce<Int>()
        once.resume(.failure(CancellationError()))
        once.resume(.success(9))
        await #expect(throws: CancellationError.self) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, any Error>) in
                once.install(continuation)
            }
        }
    }
}

@Suite(.timeLimit(.minutes(1))) struct CallbackCaptureTests {
    private final class Hooks: @unchecked Sendable {
        private let lock = NSLock()
        private var registered = 0, unregistered = 0
        var block: AnyObject?
        var counts: (registered: Int, unregistered: Int) { lock.withLock { (registered, unregistered) } }
        func register(_ block: AnyObject) { lock.withLock { registered += 1; self.block = block } }
        func unregister() { lock.withLock { unregistered += 1 } }
    }

    @Test func returnsTheFirstPolledFrameAndUnregisters() throws {
        let hooks = Hooks()
        let frame = try CallbackCapture.run(
            deadline: .now() + .seconds(5), register: hooks.register, unregister: hooks.unregister, poll: { sample }
        )
        #expect(frame == sample)
        #expect(hooks.counts == (1, 1))
    }

    @Test func aCallbackWakesThePollBeforeTheDeadline() throws {
        let hooks = Hooks()
        let polls = LockedCounter()
        let frame = try CallbackCapture.run(
            deadline: .now() + .seconds(10), register: hooks.register, unregister: hooks.unregister,
            poll: {
                if polls.next() == 1 {
                    // Fire the registered block as CoreSimulator would, from another queue.
                    let block = unsafeBitCast(hooks.block, to: (@convention(block) @Sendable () -> Void).self)
                    DispatchQueue.global().async { block() }
                    return nil
                }
                return sample
            }
        )
        #expect(frame == sample)
        #expect(polls.value == 2)
        #expect(hooks.counts == (1, 1))
    }

    @Test func timesOutAndStillUnregisters() {
        let hooks = Hooks()
        #expect(throws: FrameError.timedOut) {
            try CallbackCapture.run(
                deadline: .now() + .milliseconds(50), register: hooks.register, unregister: hooks.unregister, poll: { nil }
            )
        }
        #expect(hooks.counts == (1, 1))
    }

    @Test func aThrowingPollStillUnregisters() {
        let hooks = Hooks()
        #expect(throws: FrameError.zeroSize) {
            try CallbackCapture.run(
                deadline: .now() + .seconds(5), register: hooks.register, unregister: hooks.unregister, poll: { throw FrameError.zeroSize }
            )
        }
        #expect(hooks.counts == (1, 1))
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func next() -> Int { lock.withLock { count += 1; return count } }
}
