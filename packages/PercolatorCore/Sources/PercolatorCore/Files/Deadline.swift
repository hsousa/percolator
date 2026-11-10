import Foundation
import PercolatorProtocol
import Synchronization

/// Runs blocking filesystem work off the cooperative pool and stops waiting after `seconds`. A stalled volume can
/// block a syscall indefinitely: the work keeps its thread until the call returns, but the answer doesn't wait for it.
/// Each retry against a hung volume parks another GCD thread (no cap); a caller that retries often (#226) should coalesce.
enum Deadline {
    /// `clock` times `seconds` (tests drive it).
    static func run<T: Sendable>(
        seconds: Double, timeoutMessage: String, clock: any Clock<Duration> = ContinuousClock(), _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let once = Once(continuation)
            DispatchQueue.global(qos: .userInitiated).async { once.resume(with: Result { try work() }) }
            once.setTimer(Task {
                do { try await clock.sleep(for: .seconds(seconds)) } catch { return }
                once.resume(with: .failure(ProtocolError(code: .internalError, message: timeoutMessage)))
            })
        }
    }

    /// Resumes the continuation with whichever result comes first, and cancels the timer once one has.
    private final class Once<T: Sendable>: Sendable {
        private struct State {
            var continuation: CheckedContinuation<T, any Error>?
            var timer: Task<Void, Never>?
            var finished = false
        }

        private let state: Mutex<State>

        init(_ continuation: CheckedContinuation<T, any Error>) {
            state = Mutex(State(continuation: continuation))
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
                state.finished = true
                defer { state.continuation = nil; state.timer = nil }
                return (state.continuation, state.timer)
            }
            timer?.cancel()
            continuation?.resume(with: result)
        }
    }
}
