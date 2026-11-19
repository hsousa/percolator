import Foundation
import Synchronization

/// Runs `fire` once `delay` passes with no `poke`. Synchronous `poke` (from the stream's queue) keeps events ordered.
final class Debouncer: Sendable {
    private struct State {
        var generation = 0
        var pending: Task<Void, Never>?
        var stopped = false
    }

    private let state = Mutex(State())
    private let delay: Duration
    private let clock: any Clock<Duration>
    private let fire: @Sendable () async -> Void

    init(delay: Duration, clock: any Clock<Duration>, fire: @escaping @Sendable () async -> Void) {
        self.delay = delay
        self.clock = clock
        self.fire = fire
    }

    func poke() {
        state.withLock { state in
            guard !state.stopped else { return }
            state.pending?.cancel()
            state.generation += 1
            let generation = state.generation
            state.pending = Task { [self] in
                do { try await clock.sleep(for: delay) } catch { return }
                guard claim(generation) else { return }
                await fire()
            }
        }
    }

    /// True when `generation` is still the latest poke and the debouncer runs; it then no longer counts as pending
    /// (a later poke must not cancel the callback it is running).
    private func claim(_ generation: Int) -> Bool {
        state.withLock { state in
            guard !state.stopped, state.generation == generation else { return false }
            state.pending = nil
            return true
        }
    }

    func stop() {
        state.withLock { state in
            state.stopped = true
            state.pending?.cancel()
            state.pending = nil
        }
    }
}
