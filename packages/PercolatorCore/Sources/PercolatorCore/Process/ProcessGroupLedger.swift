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
/// leave a look-alike leaderless group.
///
/// A group whose leader is gone but whose members survive (a HUP-ignoring job) is handled member by member instead. Each
/// entry carries `aliveAt`, the last time the registry saw the group non-empty (at registration, then at every heartbeat),
/// and only a member that started at or before it is killed. While a group has members its id can't be recycled, so a
/// member that was already running when the group was last seen alive is ours; a stranger that recycled the id started
/// after the group emptied, hence after `aliveAt`. Members are killed one by one, never by `kill(-pgid)`. Whatever the
/// group spawned after its last heartbeat (seconds) survives the sweep: a bounded leak, accepted.
///
/// A terminal's shell also leaves job-control children in other process groups of its session (the PTY is its
/// controlling terminal, so a background `&` job has its own group). Their group ids aren't recorded, but they stay in
/// the shell's session, whose id is the shell's pid, the entry's `pgid`. So a PTY entry (one with the slave's device
/// number, `tty`) also has its session swept, with the same start-time rule: while a session has members its id can't be
/// recycled either. Not by controlling terminal: once the session leader exits the terminal stops being anyone's
/// controlling terminal, so a dead shell's jobs can no longer be found by it.
///
/// An entry without a start time (an old-shape file, or a start time that couldn't be read) is never reaped, only emptied.
/// Neither is an entry without `aliveAt` swept by member or by terminal.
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
        /// Device number of the PTY slave this group's leader has as controlling terminal; nil for agents.
        var tty: Int32?
        /// Seconds since the epoch at which the group was last seen non-empty.
        var aliveAt: Double?
    }

    /// `groups` is the pre-start-time shape; it is only decoded (and ignored), never written.
    private struct Contents: Codable {
        var bootTime: Int
        var entries: [Entry]?
        var groups: [Int32]?
    }

    /// A live process and when it started.
    struct Member: Equatable {
        var pid: pid_t
        var start: StartTime
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "process-groups")

    private let url: URL
    private let bootTime: @Sendable () -> Int
    private let startTime: @Sendable (pid_t) -> (sec: Int, usec: Int)?
    private let groupMembers: @Sendable (pid_t) -> [Member]
    private let sessionMembers: @Sendable (pid_t) -> [Member]
    private let clock: @Sendable () -> Date
    /// Start times captured when a group is first recorded (its leader may be dead by the time it is next recorded).
    private let io = Mutex([pid_t: StartTime?]())

    public convenience init(url: URL) {
        self.init(url: url, bootTime: ProcessGroupLedger.currentBootTime, startTime: ProcessGroupLedger.processStartTime)
    }

    /// `startTime` answers a process's start time, or nil when it doesn't exist or can't be read. `groupMembers` and
    /// `sessionMembers` list the live processes of a process group and of a session, with their start times.
    init(
        url: URL, bootTime: @escaping @Sendable () -> Int = ProcessGroupLedger.currentBootTime,
        startTime: @escaping @Sendable (pid_t) -> (sec: Int, usec: Int)? = ProcessGroupLedger.processStartTime,
        groupMembers: @escaping @Sendable (pid_t) -> [Member] = { ProcessGroupLedger.members(of: UInt32(PROC_PGRP_ONLY), $0) },
        sessionMembers: @escaping @Sendable (pid_t) -> [Member] = { ProcessGroupLedger.members(ofSession: $0) },
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.url = url
        self.bootTime = bootTime
        self.startTime = startTime
        self.groupMembers = groupMembers
        self.sessionMembers = sessionMembers
        self.clock = clock
    }

    /// The live processes `proc_listpids` finds for `type` (`PROC_PGRP_ONLY` with a group id, `PROC_ALL_PIDS` with 0).
    static func members(of type: UInt32, _ info: Int32) -> [Member] {
        pids(of: type, info).compactMap(member)
    }

    /// The live processes whose session id is `session` (there is no `proc_listpids` filter for sessions).
    static func members(ofSession session: pid_t) -> [Member] {
        pids(of: UInt32(PROC_ALL_PIDS), 0).filter { getsid($0) == session }.compactMap(member)
    }

    private static func pids(of type: UInt32, _ info: Int32) -> [pid_t] {
        let needed = proc_listpids(type, UInt32(bitPattern: info), nil, 0)
        guard needed > 0 else { return [] }
        // Room to spare: processes may appear between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(needed) / MemoryLayout<pid_t>.size + 16)
        let bytes = proc_listpids(type, UInt32(bitPattern: info), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard bytes > 0 else { return [] }
        return pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size).filter { $0 > 0 }
    }

    private static func member(_ pid: pid_t) -> Member? {
        processStartTime(pid).map { Member(pid: pid, start: StartTime(sec: $0.sec, usec: $0.usec)) }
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

    /// Atomically replaces the file with `live`; `ttys` has the controlling-terminal device of each PTY group and `aliveAt`
    /// when each group was last seen non-empty (now, for a group not listed there). Called by the registry under its lock
    /// after every change.
    func record(_ live: Set<pid_t>, ttys: [pid_t: dev_t] = [:], aliveAt: [pid_t: Date] = [:]) {
        io.withLock { captured in
            // Capture once per group; forget groups that are no longer live (their ids may be reused).
            captured = captured.filter { live.contains($0.key) }
            for group in live where !captured.keys.contains(group) {
                captured[group] = startTime(group).map { StartTime(sec: $0.sec, usec: $0.usec) }
            }
            let written = clock()
            let entries = live.sorted().map { group -> Entry in
                let start = captured[group] ?? nil
                return Entry(
                    pgid: group, startSec: start?.sec, startUsec: start?.usec, tty: ttys[group],
                    aliveAt: (aliveAt[group] ?? written).timeIntervalSince1970
                )
            }
            write(entries: entries)
        }
    }

    /// SIGKILLs every listed group that still has members and returns them, then empties the file. A group whose leader
    /// is gone is reaped by its surviving members (see the type comment), and a PTY's session sweep may kill
    /// job-control children too; neither adds to the returned group list unless it killed something.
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
                let me = getpid(), parent = getppid()
                // Never ourselves or whoever started us, whatever a list says.
                func kill(_ pid: pid_t) -> Bool {
                    guard pid > 1, pid != me, pid != parent else { return false }
                    return signal(pid, SIGKILL) == 0
                }
                for entry in contents.entries ?? [] where entry.pgid > 1 {
                    guard let sec = entry.startSec, let usec = entry.startUsec else { continue }
                    let group = entry.pgid
                    let aliveAt = entry.aliveAt
                    var groupKilled = false
                    switch startTime(group) {
                    case let live? where live.sec == sec && live.usec == usec:
                        // Only a live leader with the recorded start time is the original one.
                        if signal(-group, 0) == 0, signal(-group, SIGKILL) == 0 { groupKilled = true }
                    case nil:
                        // The leader is gone. What is left of the group can only be reached member by member.
                        if let aliveAt {
                            for member in groupMembers(group) where Self.started(member.start, atOrBefore: aliveAt) {
                                if kill(member.pid) { groupKilled = true }
                            }
                        }
                    default:
                        // A different process has this id now.
                        break
                    }
                    if groupKilled { killed.append(group) }
                    if let tty = entry.tty, tty != 0, let aliveAt {
                        for member in sessionMembers(group) where Self.started(member.start, atOrBefore: aliveAt) {
                            _ = kill(member.pid)
                        }
                    }
                }
            }
            write(entries: [])
            return killed
        }
    }

    private static func started(_ start: StartTime, atOrBefore aliveAt: Double) -> Bool {
        Double(start.sec) + Double(start.usec) / 1_000_000 <= aliveAt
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
