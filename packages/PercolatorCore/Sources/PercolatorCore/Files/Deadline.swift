import Foundation
import PercolatorProtocol
import Synchronization

/// Runs blocking filesystem work off the cooperative pool and stops waiting after `seconds`, or at once when the caller
/// is cancelled (`CancellationError`, #599). A stalled volume can block a syscall indefinitely: the work keeps its thread
/// until the call returns, but the answer doesn't wait for it. Each retry against a hung volume parks another GCD thread
/// (no cap); a caller that retries often (#226) should coalesce.
enum Deadline {
    /// `clock` times `seconds` (tests drive it).
    static func run<T: Sendable>(
        seconds: Double, timeoutMessage: String, clock: any Clock<Duration> = ContinuousClock(), _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let once = Once<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard once.set(continuation) else { return }
                DispatchQueue.global(qos: .userInitiated).async { once.resume(with: Result { try work() }) }
                once.setTimer(Task {
                    do { try await clock.sleep(for: .seconds(seconds)) } catch { return }
                    once.resume(with: .failure(ProtocolError(code: .internalError, message: timeoutMessage)))
                })
            }
        } onCancel: {
            once.resume(with: .failure(CancellationError()))
        }
    }

    /// Resumes the continuation with whichever result comes first (work, timer, cancellation), and cancels the timer once
    /// one has. A cancellation before the continuation exists resumes it as soon as it is set.
    private final class Once<T: Sendable>: Sendable {
        private struct State {
            var continuation: CheckedContinuation<T, any Error>?
            var timer: Task<Void, Never>?
            var early: Result<T, any Error>?
            var finished = false
        }

        private let state = Mutex(State())

        /// False when a result came first: the continuation was resumed with it and no work should start.
        func set(_ continuation: CheckedContinuation<T, any Error>) -> Bool {
            let early = state.withLock { state -> Result<T, any Error>? in
                if state.finished { return state.early }
                state.continuation = continuation
                return nil
            }
            guard let early else { return true }
            continuation.resume(with: early)
            return false
        }

        func setTimer(_ timer: Task<Void, Never>) {
            let finished = state.withLock { state -> Bool in
                if !state.finished { state.timer = timer }
                return state.finished
            }
            if finished { timer.cancel() }
        }

        func resume(with result: Result<T, any Error>) {
            let (continuation, timer) = state.withLock { state -> (CheckedContinuation<T, any Error>?, Task<Void, Never>?) in
                guard !state.finished else { return (nil, nil) }
                state.finished = true
                if state.continuation == nil { state.early = result }
                defer { state.continuation = nil; state.timer = nil }
                return (state.continuation, state.timer)
            }
            timer?.cancel()
            continuation?.resume(with: result)
        }
    }
}
