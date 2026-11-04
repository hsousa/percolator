import Darwin
import Foundation
import Synchronization

/// The process groups of every live `ManagedProcess` and `PTYProcess` (agents and terminals), so a shutdown that is out of time can still kill them all
/// before the daemon exits (otherwise Claude and its children would outlive it).
///
/// A group is registered at spawn and unregistered as soon as it is known to be empty, after which its id may be
/// reused and must never be signalled. `killAll` also re-checks each group with `kill(-pgid, 0)` first.
final class ProcessGroupRegistry: Sendable {
    static let shared = ProcessGroupRegistry()

    private struct State {
        var groups: Set<pid_t> = []
        /// Controlling-terminal device of the groups that are PTY sessions.
        var ttys: [pid_t: dev_t] = [:]
        /// When each group was last seen non-empty (see `ProcessGroupLedger`).
        var aliveAt: [pid_t: Date] = [:]
        var ledger: ProcessGroupLedger?
    }

    /// Ledger writes happen under this lock so the file never lags a spawn. The ledger only does file I/O and
    /// never calls back into the registry, so this can't deadlock.
    private let state = Mutex(State())

    private let now: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    var live: Set<pid_t> { state.withLock { $0.groups } }

    /// `tty` is the PTY slave's device number for a terminal's shell: it marks the group as a terminal's session, whose
    /// job-control children a crash sweep then finds by session (see `ProcessGroupLedger`).
    func register(_ group: pid_t, tty: dev_t? = nil) {
        state.withLock { state in
            guard state.groups.insert(group).inserted else { return }
            if let tty { state.ttys[group] = tty }
            state.aliveAt[group] = now()
            state.ledger?.record(state.groups, ttys: state.ttys, aliveAt: state.aliveAt)
        }
    }

    func unregister(_ group: pid_t) {
        state.withLock { state in
            guard state.groups.remove(group) != nil else { return }
            state.ttys[group] = nil
            state.aliveAt[group] = nil
            state.ledger?.record(state.groups, ttys: state.ttys, aliveAt: state.aliveAt)
        }
    }

    #if DEBUG
    /// Whether a ledger is observing (for tests).
    var isObservedForTesting: Bool { state.withLock { $0.ledger != nil } }
    #endif

    func setObserver(_ ledger: ProcessGroupLedger?) {
        state.withLock { state in
            state.ledger = ledger
            ledger?.record(state.groups, ttys: state.ttys, aliveAt: state.aliveAt)
        }
    }

    /// Re-checks every registered group: one that has emptied is unregistered (its id may be reused from now on), and the
    /// rest are stamped as seen alive, which is what lets the ledger tell a crash's survivors from a stranger that recycled
    /// a group id. `isEmpty` has `kill(-pgid, 0)`'s meaning and is injectable for tests. Only needs to run when a ledger is observing.
    func heartbeat(isEmpty: (pid_t) -> Bool = { kill(-$0, 0) != 0 && errno == ESRCH }) {
        state.withLock { state in
            guard state.ledger != nil else { return }
            let stamp = now()
            for group in state.groups {
                if isEmpty(group) {
                    state.groups.remove(group)
                    state.ttys[group] = nil
                    state.aliveAt[group] = nil
                } else {
                    state.aliveAt[group] = stamp
                }
            }
            state.ledger?.record(state.groups, ttys: state.ttys, aliveAt: state.aliveAt)
        }
    }

    /// SIGKILLs every registered group that still has members and returns the ones signalled. Afterwards the ledger is
    /// rewritten with whatever is registered now (normally nothing), so a later start never probes ids of groups
    /// killed here, which could have been reused by unrelated processes.
    /// `signal` is injectable for tests; it has `kill(2)`'s shape.
    @discardableResult
    func killAll(signal: (pid_t, Int32) -> Int32 = { Darwin.kill($0, $1) }) -> [pid_t] {
        let registered = state.withLock { state -> [pid_t] in
            defer {
                state.groups.removeAll()
                state.ttys.removeAll()
                state.aliveAt.removeAll()
            }
            return Array(state.groups)
        }
        var killed: [pid_t] = []
        for group in registered where group > 1 {
            // An empty group's id may already belong to someone else; only signal groups that still exist.
            guard signal(-group, 0) == 0 else { continue }
            if signal(-group, SIGKILL) == 0 { killed.append(group) }
        }
        state.withLock { $0.ledger?.record($0.groups, ttys: $0.ttys, aliveAt: $0.aliveAt) }
        return killed
    }
}
