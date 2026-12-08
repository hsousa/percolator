import Darwin
import Foundation

/// Snapshot of the machine's process parent links, process groups and sessions.
struct ProcessTree: Sendable {
    var parent: [Int32: Int32]
    /// Process group id (`pbi_pgid`). Agents are spawned as their own group leader (pgid == root pid).
    var group: [Int32: Int32] = [:]
    /// Session id (`getsid`). Terminal shells are session leaders (sid == shell pid).
    var session: [Int32: Int32] = [:]
    /// Start time (`pbi_start_tvsec`/`usec`): a slot job's call shell is matched to its tool call by it (#1101).
    var started: [Int32: Date] = [:]

    /// `pid` followed by its ancestors, nearest first. Stops at a missing parent, pid 0 or a cycle.
    func ancestry(of pid: Int32) -> [Int32] {
        var chain = [pid]
        var visited: Set<Int32> = [pid]
        var current = pid
        while let next = parent[current], next > 0, visited.insert(next).inserted {
            chain.append(next)
            current = next
        }
        return chain
    }

    /// Each parent's children (pid order).
    func children() -> [Int32: [Int32]] {
        Dictionary(grouping: parent.keys.sorted()) { parent[$0] ?? 0 }
    }

    /// Every process below `pid` in `children`, `pid` excluded; a cycle ends there.
    static func descendants(of pid: Int32, in children: [Int32: [Int32]]) -> [Int32] {
        var found: [Int32] = []
        var visited: Set<Int32> = [pid]
        var pending = [pid]
        while let next = pending.popLast() {
            for child in children[next] ?? [] where visited.insert(child).inserted {
                found.append(child)
                pending.append(child)
            }
        }
        return found
    }

    /// All live processes, read with libproc (`proc_listpids` + `PROC_PIDTBSDINFO`) and `getsid`.
    static func live() -> ProcessTree {
        var tree = ProcessTree(parent: [:])
        for pid in allPIDs() {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { continue }
            tree.parent[pid] = Int32(bitPattern: info.pbi_ppid)
            tree.group[pid] = Int32(bitPattern: info.pbi_pgid)
            tree.started[pid] = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
            let sid = getsid(pid)
            if sid > 0 { tree.session[pid] = sid }
        }
        return tree
    }

    private static func allPIDs() -> [Int32] {
        let needed = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard needed > 0 else { return [] }
        // Room to spare: processes may appear between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(needed) / MemoryLayout<pid_t>.size + 16)
        let bytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard bytes > 0 else { return [] }
        return pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size).filter { $0 > 0 }
    }
}
