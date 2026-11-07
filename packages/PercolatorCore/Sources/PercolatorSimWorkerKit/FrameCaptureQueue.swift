import Foundation

/// The bounded, cancellable hand-off between an async caller and one blocking capture queue.
///
/// Captures run one at a time on a private serial queue (never the cooperative pool). The caller's wait ends at the
/// first of completion, `timeout` and cancellation; a capture it abandoned still runs to its end on the queue (its
/// slot is released then). `pending` counts in-flight + abandoned captures; at `maxPending` further calls fail `busy`.
/// A capture queued behind an abandoned one is skipped when its caller is already gone.
final class FrameCaptureQueue: @unchecked Sendable {
    private let maxPending: Int
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var count = 0

    init(maxPending: Int, queue: DispatchQueue = DispatchQueue(label: "percolator-sim-worker.framebuffer")) {
        self.maxPending = maxPending
        self.queue = queue
    }

    var pending: Int { lock.withLock { count } }

    /// Runs `work` on the capture queue (after the captures already queued).
    func enqueue(_ work: @escaping @Sendable () -> Void) { queue.async(execute: work) }

    func nextFrame(timeout: Duration, capture: @escaping @Sendable (DispatchTime) throws -> Frame) async throws -> Frame {
        try Task.checkCancellation()
        guard reserve() else { throw FrameError.busy }

        let once = ResumeOnce<Frame>()
        let deadline = DispatchTime.now() + Self.dispatchInterval(timeout)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                once.install(continuation)
                queue.async { [self] in
                    // Nobody is waiting any more (timed out or cancelled while queued): do not capture for no one.
                    let result: Result<Frame, any Error> = once.isResolved
                        ? .failure(CancellationError())
                        : Result { try autoreleasepool { try capture(deadline) } }
                    release()
                    once.resume(result)
                }
                DispatchQueue.global().asyncAfter(deadline: deadline) { once.resume(.failure(FrameError.timedOut)) }
            }
        } onCancel: {
            once.resume(.failure(CancellationError()))
        }
    }

    private func reserve() -> Bool {
        lock.withLock {
            guard count < maxPending else { return false }
            count += 1
            return true
        }
    }

    private func release() { lock.withLock { count -= 1 } }

    static func dispatchInterval(_ duration: Duration) -> DispatchTimeInterval {
        let (seconds, attoseconds) = duration.components
        return .nanoseconds(Int(clamping: seconds * 1_000_000_000 + attoseconds / 1_000_000_000))
    }
}

/// Callback-driven wait for a frame: registers a wake block, polls, and always unregisters.
enum CallbackCapture {
    static func run(
        deadline: DispatchTime,
        register: (AnyObject) -> Void,
        unregister: () -> Void,
        poll: () throws -> Frame?
    ) throws -> Frame {
        let signal = DispatchSemaphore(value: 0)
        // The real blocks take arguments (damage: an NSArray of rects); they are never read, so a no-argument block
        // is ABI-safe and nothing is retained or buffered per callback.
        let wake: @convention(block) () -> Void = { signal.signal() }
        let block = unsafeBitCast(wake, to: AnyObject.self)
        // CoreSimulator holds the block unretained as far as Swift can see: keep `wake` and `block` alive until after
        // unregister so the registered block can never be released while a callback may still fire.
        return try withExtendedLifetime((wake, block)) {
            register(block)
            defer { unregister() }
            while true {
                if let frame = try poll() { return frame }
                if DispatchTime.now() >= deadline || signal.wait(timeout: deadline) == .timedOut {
                    throw FrameError.timedOut
                }
            }
        }
    }
}

/// A continuation resumed by whichever of completion, timeout or cancellation comes first; later resumes are dropped.
/// A resume that arrives before `install` is kept and delivered on install.
final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, any Error>?
    private var early: Result<Value, any Error>?
    private var done = false

    func install(_ continuation: CheckedContinuation<Value, any Error>) {
        lock.lock()
        if let early {
            self.early = nil
            lock.unlock()
            continuation.resume(with: early)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    var isResolved: Bool { lock.withLock { done } }

    func resume(_ result: Result<Value, any Error>) {
        lock.lock()
        guard !done else { lock.unlock(); return }
        done = true
        guard let continuation else { early = result; lock.unlock(); return }
        self.continuation = nil
        lock.unlock()
        continuation.resume(with: result)
    }
}
