import Darwin
import Synchronization

/// The process groups of every live `ManagedProcess`, so a shutdown that is out of time can still kill them all
/// before the daemon exits (otherwise Claude and its children would outlive it).
///
/// A group is registered at spawn and unregistered as soon as it is known to be empty, after which its id may be
/// reused and must never be signalled. `killAll` also re-checks each group with `kill(-pgid, 0)` first.
final class ProcessGroupRegistry: Sendable {
    static let shared = ProcessGroupRegistry()

    private let groups = Mutex<Set<pid_t>>([])

    init() {}

    var live: Set<pid_t> { groups.withLock { $0 } }

    func register(_ group: pid_t) {
        groups.withLock { _ = $0.insert(group) }
    }

    func unregister(_ group: pid_t) {
        groups.withLock { _ = $0.remove(group) }
    }

    /// SIGKILLs every registered group that still has members and returns the ones signalled.
    /// `signal` is injectable for tests; it has `kill(2)`'s shape.
    @discardableResult
    func killAll(signal: (pid_t, Int32) -> Int32 = { Darwin.kill($0, $1) }) -> [pid_t] {
        let registered = groups.withLock { groups -> [pid_t] in
            defer { groups.removeAll() }
            return Array(groups)
        }
        var killed: [pid_t] = []
        for group in registered where group > 1 {
            // An empty group's id may already belong to someone else; only signal groups that still exist.
            guard signal(-group, 0) == 0 else { continue }
            if signal(-group, SIGKILL) == 0 { killed.append(group) }
        }
        return killed
    }
}
