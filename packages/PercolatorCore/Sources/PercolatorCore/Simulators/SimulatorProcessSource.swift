import Darwin
import Foundation

/// What one process costs: its physical footprint now and the CPU time (user + system) it used since it started.
struct ProcessUsage: Sendable, Equatable {
    var footprintBytes: UInt64
    var cpuNanoseconds: UInt64
}

/// The machine's processes as the booted inventory reads them (#1304). Blocking. Tests inject a fake tree.
protocol SimulatorProcessSource: Sendable {
    func tree() -> ProcessTree
    /// The executable's name.
    func name(of pid: Int32) -> String?
    func arguments(of pid: Int32) -> [String]
    /// nil for a process that is gone or can't be read.
    func usage(of pid: Int32) -> ProcessUsage?
}

extension SimulatorProcessSource {
    /// Per device of `udids` (uppercased), every process of its tree: the `launchd_sim` whose argv names the device (its
    /// data path holds the udid) and that process's descendants. A device without one is absent.
    func simulatorProcesses(udids: Set<String>) -> [String: [Int32: ProcessUsage]] {
        guard !udids.isEmpty else { return [:] }
        let tree = tree()
        var roots: [String: Int32] = [:]
        for pid in tree.parent.keys where name(of: pid) == "launchd_sim" {
            let line = arguments(of: pid).joined(separator: " ").uppercased()
            if let udid = udids.first(where: { line.contains($0) }) { roots[udid] = pid }
        }
        guard !roots.isEmpty else { return [:] }
        let children = tree.children()
        return roots.mapValues { root in
            var usages: [Int32: ProcessUsage] = [:]
            for pid in [root] + ProcessTree.descendants(of: root, in: children) {
                if let usage = usage(of: pid) { usages[pid] = usage }
            }
            return usages
        }
    }
}

/// libproc and `sysctl`.
struct LiveSimulatorProcesses: SimulatorProcessSource {
    func tree() -> ProcessTree { ProcessTree.live() }

    func name(of pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }

    func arguments(of pid: Int32) -> [String] {
        var query: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&query, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&query, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        // `argc`, the executable path, NUL padding, then `argc` NUL-terminated arguments (the environment follows).
        let count = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var rest = buffer[MemoryLayout<Int32>.size..<size].drop { $0 != 0 }.drop { $0 == 0 }
        var arguments: [String] = []
        while arguments.count < count, !rest.isEmpty {
            let argument = rest.prefix { $0 != 0 }
            arguments.append(String(decoding: argument, as: UTF8.self))
            rest = rest.dropFirst(argument.count + 1)
        }
        return arguments
    }

    func usage(of pid: Int32) -> ProcessUsage? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard status == 0 else { return nil }
        // The times are in Mach time units, not nanoseconds (Apple silicon).
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let ticks = info.ri_user_time &+ info.ri_system_time
        let nanoseconds = timebase.denom == 0 ? ticks : ticks / UInt64(timebase.denom) * UInt64(timebase.numer)
        return ProcessUsage(footprintBytes: info.ri_phys_footprint, cpuNanoseconds: nanoseconds)
    }
}
