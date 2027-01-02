import Darwin
import Slots

/// Reads what uses the Mac's memory while the gate holds a run (#1738). Nothing here fails a run: an unreadable store
/// counts no runs, an unreadable number is nil.
enum MemorySampler {
    static func usage(level: MemoryPressure, store: SlotStore) -> MemoryUsage {
        // Only the running tickets matter: no pressure read, no build folder probe.
        let pools = (try? store.snapshot(readPressure: { nil }, buildLock: { _ in nil }))?.pools ?? []
        return MemoryUsage(
            level: level, processes: ProcessTree.system(), runs: Set(pools.flatMap(\.running).map(\.pid)),
            availableBytes: availableBytes(), swapUsedBytes: swapUsedBytes()
        )
    }

    /// Free (speculative included), file-backed and purgeable pages.
    private static func availableBytes() -> UInt64? {
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard status == KERN_SUCCESS else { return nil }
        let pages = UInt64(statistics.free_count) + UInt64(statistics.external_page_count) + UInt64(statistics.purgeable_count)
        return pages * UInt64(getpagesize())
    }

    private static func swapUsedBytes() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 ? usage.xsu_used : nil
    }
}
