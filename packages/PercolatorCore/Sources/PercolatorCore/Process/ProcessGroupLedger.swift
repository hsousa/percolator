import Darwin
import Foundation
import os
import Synchronization

/// The process groups the daemon owns, persisted so the next daemon can kill whatever a crash left behind.
///
/// The registry knows every live group (agents and terminals), so one small file covers them all. The file holds
/// `{bootTime, entries: [{pgid, startSec, startUsec}]}`; a different boot time means the ids may belong to unrelated
/// processes and the file is ignored.
///
/// Within one boot a pid can still be reused (the counter wraps), so each entry also carries the start time of the
/// group leader, captured when the group is first recorded. At reap: a live process `pgid` with a different start time
/// is a reused pid and is skipped, and only a leader that exists with the SAME start time has its group killed. A group
/// whose leader no longer exists is never reaped: a stranger that recycled the pid, called setsid() and exited would
/// leave a look-alike leaderless group. Accepted leak: a HUP-ignoring background job whose leader died survives a crash
/// (a follow-up under #49 can add member start-time checks with a `writtenAt` stamp). An entry without a start time
/// (an old-shape file, or a start time that couldn't be read) is never reaped, only emptied.
///
/// Locking: `io` serialises file access and guards the start-time cache within this ledger. The ledger never calls
/// back into the registry, so it is safe to call `record` while holding the registry's lock.
public final class ProcessGroupLedger: Sendable {
    struct StartTime: Codable, Equatable {
        var sec: Int
        var usec: Int
    }

    private struct Entry: Codable {
        var pgid: Int32
        var startSec: Int?
        var startUsec: Int?
    }

    /// `groups` is the pre-start-time shape; it is only decoded (and ignored), never written.
    private struct Contents: Codable {
        var bootTime: Int
        var entries: [Entry]?
        var groups: [Int32]?
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "process-groups")

    private let url: URL
    private let bootTime: @Sendable () -> Int
    private let startTime: @Sendable (pid_t) -> (sec: Int, usec: Int)?
    /// Start times captured when a group is first recorded (its leader may be dead by the time it is next recorded).
    private let io = Mutex([pid_t: StartTime?]())

    public convenience init(url: URL) {
        self.init(url: url, bootTime: ProcessGroupLedger.currentBootTime, startTime: ProcessGroupLedger.processStartTime)
    }

    /// `startTime` answers a process's start time, or nil when it doesn't exist or can't be read.
    init(
        url: URL, bootTime: @escaping @Sendable () -> Int = ProcessGroupLedger.currentBootTime,
        startTime: @escaping @Sendable (pid_t) -> (sec: Int, usec: Int)? = ProcessGroupLedger.processStartTime
    ) {
        self.url = url
        self.bootTime = bootTime
        self.startTime = startTime
    }

    /// Seconds since the epoch at which the system booted (`sysctl kern.boottime`); 0 means unknown, and an unknown
    /// boot time never matches: nothing is reaped (a reboot can't be ruled out).
    static func currentBootTime() -> Int {
        var value = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &value, &size, nil, 0) == 0 else { return 0 }
        return Int(value.tv_sec)
    }

    /// When `pid` started, or nil if there is no such process or it can't be read (an unreaped zombie doesn't answer here either, so a zombie leader is skipped, which is safe).
    static func processStartTime(_ pid: pid_t) -> (sec: Int, usec: Int)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return (Int(info.pbi_start_tvsec), Int(info.pbi_start_tvusec))
    }

    /// Atomically replaces the file with `live`. Called by the registry under its lock after every change.
    func record(_ live: Set<pid_t>) {
        io.withLock { captured in
            // Capture once per group; forget groups that are no longer live (their ids may be reused).
            captured = captured.filter { live.contains($0.key) }
            for group in live where !captured.keys.contains(group) {
                captured[group] = startTime(group).map { StartTime(sec: $0.sec, usec: $0.usec) }
            }
            let entries = live.sorted().map { group -> Entry in
                let start = captured[group] ?? nil
                return Entry(pgid: group, startSec: start?.sec, startUsec: start?.usec)
            }
            write(entries: entries)
        }
    }

    /// SIGKILLs every listed group that still has members and returns them, then empties the file.
    /// A missing or corrupt file is treated as empty; a file from another boot is ignored and emptied.
    /// An empty group is never signalled (its id may have been reused), hence the `0` probe first.
    @discardableResult
    func reapOrphans(signal: (pid_t, Int32) -> Int32 = { Darwin.kill($0, $1) }) -> [pid_t] {
        io.withLock { captured in
            captured = [:]
            guard let data = try? Data(contentsOf: url) else { return [] }
            guard let contents = try? JSONDecoder().decode(Contents.self, from: data) else {
                write(entries: [])
                return []
            }
            var killed: [pid_t] = []
            let now = bootTime()
            if now != 0, contents.bootTime != 0, contents.bootTime == now {
                for entry in contents.entries ?? [] where entry.pgid > 1 {
                    guard let sec = entry.startSec, let usec = entry.startUsec else { continue }
                    let group = entry.pgid
                    // Only a live leader with the recorded start time is the original one; anything else is skipped.
                    guard let live = startTime(group), live.sec == sec, live.usec == usec else { continue }
                    guard signal(-group, 0) == 0 else { continue }
                    if signal(-group, SIGKILL) == 0 { killed.append(group) }
                }
            }
            write(entries: [])
            return killed
        }
    }

    private func write(entries: [Entry]) {
        guard let data = try? JSONEncoder().encode(Contents(bootTime: bootTime(), entries: entries, groups: nil)) else { return }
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
