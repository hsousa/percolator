import Darwin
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
        var ledger: ProcessGroupLedger?
    }

    /// Ledger writes happen under this lock so the file never lags a spawn. The ledger only does file I/O and
    /// never calls back into the registry, so this can't deadlock.
    private let state = Mutex(State())

    init() {}

    var live: Set<pid_t> { state.withLock { $0.groups } }

    func register(_ group: pid_t) {
        state.withLock { state in
            guard state.groups.insert(group).inserted else { return }
            state.ledger?.record(state.groups)
        }
    }

    func unregister(_ group: pid_t) {
        state.withLock { state in
            guard state.groups.remove(group) != nil else { return }
            state.ledger?.record(state.groups)
        }
    }

    func setObserver(_ ledger: ProcessGroupLedger?) {
        state.withLock { state in
            state.ledger = ledger
            ledger?.record(state.groups)
        }
    }

    /// SIGKILLs every registered group that still has members and returns the ones signalled. Afterwards the ledger is
    /// rewritten with whatever is registered now (normally nothing), so a later start never probes ids of groups
    /// killed here, which could have been reused by unrelated processes.
    /// `signal` is injectable for tests; it has `kill(2)`'s shape.
    @discardableResult
    func killAll(signal: (pid_t, Int32) -> Int32 = { Darwin.kill($0, $1) }) -> [pid_t] {
        let registered = state.withLock { state -> [pid_t] in
            defer { state.groups.removeAll() }
            return Array(state.groups)
        }
        var killed: [pid_t] = []
        for group in registered where group > 1 {
            // An empty group's id may already belong to someone else; only signal groups that still exist.
            guard signal(-group, 0) == 0 else { continue }
            if signal(-group, SIGKILL) == 0 { killed.append(group) }
        }
        state.withLock { $0.ledger?.record($0.groups) }
        return killed
    }
}
