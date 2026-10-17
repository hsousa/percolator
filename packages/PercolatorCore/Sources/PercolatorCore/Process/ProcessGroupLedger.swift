import Darwin
import Foundation
import os
import Synchronization

/// The process groups the daemon owns, persisted so the next daemon can kill whatever a crash left behind.
///
/// The registry knows every live group (agents and terminals), so one small file covers them all. The file holds
/// `{bootTime, groups}`; a different boot time means the ids may belong to unrelated processes and the file is ignored.
///
/// Locking: `io` serialises file access within this ledger. The ledger never calls back into the registry, so it
/// is safe to call `record` while holding the registry's lock.
public final class ProcessGroupLedger: Sendable {
    private struct Contents: Codable {
        var bootTime: Int
        var groups: [Int32]
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "process-groups")

    private let url: URL
    private let bootTime: @Sendable () -> Int
    private let io = Mutex(())

    public convenience init(url: URL) {
        self.init(url: url, bootTime: ProcessGroupLedger.currentBootTime)
    }

    init(url: URL, bootTime: @escaping @Sendable () -> Int) {
        self.url = url
        self.bootTime = bootTime
    }

    /// Seconds since the epoch at which the system booted (`sysctl kern.boottime`); 0 means unknown, and an unknown
    /// boot time never matches: nothing is reaped (a reboot can't be ruled out).
    static func currentBootTime() -> Int {
        var value = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &value, &size, nil, 0) == 0 else { return 0 }
        return Int(value.tv_sec)
    }

    /// Atomically replaces the file with `live`. Called by the registry under its lock after every change.
    func record(_ live: Set<pid_t>) {
        io.withLock { _ in write(groups: live.sorted()) }
    }

    /// SIGKILLs every listed group that still has members and returns them, then empties the file.
    /// A missing or corrupt file is treated as empty; a file from another boot is ignored and emptied.
    /// An empty group is never signalled (its id may have been reused), hence the `0` probe first.
    @discardableResult
    func reapOrphans(signal: (pid_t, Int32) -> Int32 = { Darwin.kill($0, $1) }) -> [pid_t] {
        io.withLock { _ in
            guard let data = try? Data(contentsOf: url) else { return [] }
            guard let contents = try? JSONDecoder().decode(Contents.self, from: data) else {
                write(groups: [])
                return []
            }
            var killed: [pid_t] = []
            let now = bootTime()
            if now != 0, contents.bootTime != 0, contents.bootTime == now {
                for group in contents.groups where group > 1 {
                    guard signal(-group, 0) == 0 else { continue }
                    if signal(-group, SIGKILL) == 0 { killed.append(group) }
                }
            }
            write(groups: [])
            return killed
        }
    }

    private func write(groups: [pid_t]) {
        guard let data = try? JSONEncoder().encode(Contents(bootTime: bootTime(), groups: groups)) else { return }
        // Best effort: a failed write only costs the next daemon an orphan sweep it could have made.
        do { try data.write(to: url, options: .atomic) } catch {
            Self.logger.warning("process-group ledger write failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension ProcessGroupRegistry {
    /// Writes the current set to `ledger` now and after every register/unregister; `nil` stops.
    func observe(_ ledger: ProcessGroupLedger?) {
        setObserver(ledger)
    }
}
