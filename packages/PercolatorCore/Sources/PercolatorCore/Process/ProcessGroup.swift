import Darwin
import Foundation
import Synchronization

/// Exit state and group signalling for one spawned process group (the leader's pid is the group id).
///
/// Locking: one mutex (`state`) guards the exit state. It is held only for short, bounded work (`kill(2)` probes and
/// signals, bookkeeping, and, when the group turns out to be gone, `markGone`'s registry update, which includes the
/// ledger's atomic file write) and never across a sleep or an await; waiters are resumed after it is released. So the
/// signal path never waits on anything `terminate`'s polling loop holds.
///
/// Residual race: a group id can be reused only after the leader is reaped *and* the group is empty. The liveness check
/// and the kill happen under one lock, so a concurrent `reaped` can't flip the state in between; pid recycling inside
/// the remaining window (leader reaped, group found non-empty, last member exits, id recycled, all within microseconds)
/// is not realistic.
final class ProcessGroup: Sendable {
    private struct State {
        var termination: Termination?
        /// Set once the process group is known to be empty; after that its id may be reused, so it is never signalled again.
        /// Flips at most once, and is the only place the registry entry is removed.
        var groupGone = false
        var waiters: [CheckedContinuation<Termination, Never>] = []
    }

    let pid: pid_t
    private let state = Mutex(State())
    private let registry: ProcessGroupRegistry
    private let kill: @Sendable (pid_t, Int32) -> Int32

    /// Registers the group (with the PTY's device when it is a terminal's). `kill` has `kill(2)`'s shape and is injectable for tests.
    init(pid: pid_t, registry: ProcessGroupRegistry, tty: dev_t? = nil, kill: @escaping @Sendable (pid_t, Int32) -> Int32 = { Darwin.kill($0, $1) }) {
        self.pid = pid
        self.registry = registry
        self.kill = kill
        registry.register(pid, tty: tty)
    }

    var termination: Termination? {
        state.withLock { $0.termination }
    }

    /// True once the leader is reaped and the group is known to be empty.
    var isGone: Bool {
        state.withLock { $0.groupGone }
    }

    /// Sends `signal` to the group only if it may still have members. The liveness check and the kill happen under one lock,
    /// so a concurrent `reaped` can't flip the state in between. Returns whether a signal was sent.
    @discardableResult
    func signal(_ signal: Int32) -> Bool {
        state.withLock { state in
            guard mayBeAlive(&state) else { return false }
            _ = kill(-pid, signal)
            return true
        }
    }

    /// Sends `signal` to the leader alone (not the group), only while it is unreaped: its pid can't be reused before the
    /// reap, and the check and the kill happen under the lock `reaped` takes. Returns whether a signal was sent.
    @discardableResult
    func signalLeader(_ signal: Int32) -> Bool {
        state.withLock { state in
            guard state.termination == nil else { return false }
            _ = kill(pid, signal)
            return true
        }
    }

    /// Reaps the leader on a dedicated thread (it blocks in waitpid(2) for the process's whole life), then marks the group.
    func startReaper(onReaped: @escaping @Sendable (Termination) -> Void = { _ in }) {
        let pid = pid
        Thread.detachNewThread { [self] in
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            let termination = Termination(waitStatus: status)
            reaped(termination)
            onReaped(termination)
            // A member that outlives the leader (or a group the kernel hasn't finished emptying) would otherwise stay
            // registered until a heartbeat or a signal looks again: keep looking until it is empty.
            while !isGone {
                Thread.sleep(forTimeInterval: Self.emptyRecheckInterval)
                state.withLock { _ = mayBeAlive(&$0) }
            }
        }
    }

    private static let emptyRecheckInterval: TimeInterval = 0.1

    /// Records the leader's exit. Once it is reaped its id stays a valid group id only while members survive (the kernel
    /// doesn't reuse an id that is still a live group); if nothing is left, the group is never signalled again.
    func reaped(_ termination: Termination) {
        let waiters = state.withLock { state in
            state.termination = termination
            if !state.groupGone, groupIsEmpty() { markGone(&state) }
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters {
            waiter.resume(returning: termination)
        }
    }

    /// Test seam: callers parked in `waitForExit()`.
    var waiterCount: Int { state.withLock { $0.waiters.count } }

    func waitForExit() async -> Termination {
        await withCheckedContinuation { continuation in
            let finished = state.withLock { state -> Termination? in
                if let termination = state.termination { return termination }
                state.waiters.append(continuation)
                return nil
            }
            if let finished { continuation.resume(returning: finished) }
        }
    }

    /// `signals` now, then SIGKILL after `grace` if the group hasn't emptied. Safe after exit.
    /// `beforeKill` runs just before the SIGKILL, and only if the group is still alive at that point.
    @discardableResult
    func terminate(signals: [Int32] = [SIGTERM], grace: Duration = .seconds(3), beforeKill: @Sendable () -> Void = {}) async -> Termination {
        for signal in signals { self.signal(signal) }
        let deadline = ContinuousClock.now + grace
        while state.withLock({ mayBeAlive(&$0) }), ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { break } // cancelled: escalate now
        }
        if state.withLock({ mayBeAlive(&$0) }) {
            beforeKill()
            signal(SIGKILL)
        }
        return await waitForExit()
    }

    /// Called with the lock held. True while the group may still have members; flips `groupGone` when it finds it empty.
    private func mayBeAlive(_ state: inout State) -> Bool {
        if state.groupGone { return false }
        // An unreaped leader keeps the group non-empty, so ESRCH before the leader is reaped can't happen.
        if groupIsEmpty() {
            markGone(&state)
            return false
        }
        return true
    }

    private func groupIsEmpty() -> Bool {
        kill(-pid, 0) != 0 && errno == ESRCH
    }

    private func markGone(_ state: inout State) {
        state.groupGone = true
        registry.unregister(pid)
    }
}
