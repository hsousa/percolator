import Darwin
import Foundation
import Slots

/// A job's process tree via libproc: the child, its process group, and every descendant (`proc_listchildpids`
/// recursion, so helpers that left the group are found while their parent lives).
enum ProcessTree {
    /// A pid plus its start time, so a recycled pid is never mistaken for (or signalled as) the original.
    struct Identity: Hashable, Sendable {
        var pid: pid_t
        var start: UInt64
    }

    private static let zombieStatus: UInt32 = 5  // SZOMB (sys/proc.h)

    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(max(info.numer, 1)), UInt64(max(info.denom, 1)))
    }()

    /// The tree's pids: `root`, its group (`root` is the group leader), and all their descendants. Excludes this process.
    static func pids(root: pid_t) -> [pid_t] {
        var seen: Set<pid_t> = []
        var queue = [root] + list { proc_listpgrppids(root, $0, $1) }
        var ordered: [pid_t] = []
        var index = 0
        while index < queue.count {
            let pid = queue[index]
            index += 1
            guard seen.insert(pid).inserted else { continue }
            ordered.append(pid)
            queue += list { proc_listchildpids(pid, $0, $1) }
        }
        let me = getpid()
        return ordered.filter { $0 > 0 && $0 != me }
    }

    /// `proc_list*pids` into a growing buffer (the call returns a pid count; a full buffer may mean more).
    private static func list(_ call: (UnsafeMutableRawPointer, Int32) -> Int32) -> [pid_t] {
        var capacity = 64
        while true {
            var buffer = [pid_t](repeating: 0, count: capacity)
            let count = buffer.withUnsafeMutableBytes { raw in call(raw.baseAddress!, Int32(raw.count)) }
            guard count > 0 else { return [] }
            if Int(count) < capacity || capacity >= 1 << 16 { return buffer.prefix(min(Int(count), capacity)).filter { $0 > 0 } }
            capacity *= 2
        }
    }

    private static func bsdInfo(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    /// Nil when the process is gone.
    static func identity(_ pid: pid_t) -> Identity? {
        guard let info = bsdInfo(pid) else { return nil }
        return Identity(pid: pid, start: info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec)
    }

    /// The same process (start time) still exists and is not a zombie.
    static func isAlive(_ identity: Identity) -> Bool {
        guard let info = bsdInfo(identity.pid) else { return false }
        return info.pbi_status != zombieStatus && info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec == identity.start
    }

    /// User + system CPU in nanoseconds (libproc reports Mach time units). Nil for a gone or zombie process.
    static func cpuNanoseconds(_ pid: pid_t) -> UInt64? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
        let ticks = info.pti_total_user &+ info.pti_total_system
        return ticks.multipliedReportingOverflow(by: timebase.numer).overflow
            ? ticks / timebase.denom * timebase.numer
            : ticks * timebase.numer / timebase.denom
    }

    /// Physical footprint in bytes (what Activity Monitor's Memory column shows). Nil for a gone process.
    static func footprint(_ pid: pid_t) -> UInt64? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? info.ri_phys_footprint : nil
    }

    /// CPU per live process of the tree (an activity sample).
    static func cpuSample(root: pid_t) -> [Int32: UInt64] {
        var cpu: [Int32: UInt64] = [:]
        for pid in pids(root: root) {
            if let value = cpuNanoseconds(pid) { cpu[pid] = value }
        }
        return cpu
    }

    /// Every process of the Mac for a `MemoryUsage` (~10 ms for 1200). Another user's has no readable footprint.
    static func system() -> [MemoryUsage.Process] {
        list { proc_listallpids($0, $1) }.compactMap { pid in
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
            return MemoryUsage.Process(
                pid: pid, parent: Int32(bitPattern: info.pbsi_ppid), group: Int32(bitPattern: info.pbsi_pgid),
                name: executable(pid) ?? withUnsafeBytes(of: info.pbsi_comm) { cString($0) }, bytes: footprint(pid)
            )
        }
    }

    /// The executable's file name (`pbsi_comm` cuts it at 15 characters).
    private static func executable(_ pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let count = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard count > 0 else { return nil }
        return buffer.prefix(Int(count)).split(separator: UInt8(ascii: "/")).last.map { String(decoding: $0, as: UTF8.self) }
    }

    /// The tree for a hang report (gone processes skipped).
    static func snapshot(root: pid_t) -> [TreeProcess] {
        pids(root: root).compactMap { pid in
            guard let info = bsdInfo(pid) else { return nil }
            let name = withUnsafeBytes(of: info.pbi_name) { cString($0) }
            let comm = withUnsafeBytes(of: info.pbi_comm) { cString($0) }
            return TreeProcess(
                pid: pid, ppid: Int32(info.pbi_ppid), name: name.isEmpty ? comm : name, arguments: arguments(pid),
                cpuNanoseconds: cpuNanoseconds(pid) ?? 0
            )
        }
    }

    private static func cString(_ bytes: UnsafeRawBufferPointer) -> String {
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// argv joined by spaces (`KERN_PROCARGS2`: argc, exec path, padding, argv…); empty when unreadable.
    static func arguments(_ pid: pid_t) -> String {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return "" }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return "" }
        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }  // exec path
        while index < size, buffer[index] == 0 { index += 1 }  // padding
        var words: [String] = []
        while index < size, words.count < Int(argc) {
            let begin = index
            while index < size, buffer[index] != 0 { index += 1 }
            words.append(String(decoding: buffer[begin..<index], as: UTF8.self))
            index += 1
        }
        return words.joined(separator: " ")
    }
}
