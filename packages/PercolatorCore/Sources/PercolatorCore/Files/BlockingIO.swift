import Foundation
import PercolatorProtocol
import Synchronization

/// The daemon's I/O executor (#649): blocking file work (reads, stats, atomic writes) runs on its GCD queue, never on a
/// cooperative-pool thread. The pool has one thread per core and never grows, so a few threads stuck on a slow disk stall
/// every unrelated request; GCD's workqueue adds threads while its own block in syscalls. `Task.detached` is no way out:
/// it runs on the same pool. An actor that writes on most calls gets its own serial queue as executor instead
/// (`StateStore`, `HostCacheStore`). `BlockingIOGuardTests` flags the known patterns.
enum BlockingIO {
    static let queueLabel = "dev.percolator.daemon.io"
    static let queue = DispatchQueue(label: queueLabel, qos: .userInitiated, attributes: .concurrent)

    /// `work` on the I/O queue. A cancelled caller stops waiting at once (`CancellationError`; work not yet started never
    /// starts); work already running keeps its thread until it returns, its result dropped.
    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await run(timeout: nil, work)
    }

    /// `work` on the I/O queue, run and awaited even for a cancelled caller (#761): cleanup that must happen (a removal)
    /// or a read whose absence would be taken for "nothing there".
    static func runToCompletion<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    /// `run`, also giving up with `ProtocolError(.internalError, timeout.message)` once `timeout.clock` passes
    /// `timeout.seconds` (`Deadline`).
    static func run<T: Sendable>(
        timeout: (seconds: Double, message: String, clock: any Clock<Duration>)?, _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let once = Once<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard once.set(continuation) else { return }
                queue.async {
                    guard once.isPending else { return }
                    once.resume(with: Result { try work() })
                }
                guard let timeout else { return }
                once.setTimer(Task {
                    do { try await timeout.clock.sleep(for: .seconds(timeout.seconds)) } catch { return }
                    once.resume(with: .failure(ProtocolError(code: .internalError, message: timeout.message)))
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

        /// No result yet: queued work still has a caller to answer.
        var isPending: Bool { state.withLock { !$0.finished } }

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
