import Darwin
import Testing

/// A process's scheduling priority as the kernel reports it (#644): its first thread's base priority, which follows the
/// thread's QoS class (default 31, utility 20).
enum SchedulingPriority {
    static let utility: Int32 = 20

    /// `pid`'s first thread's base priority; nil when it can't be read (gone, not ours).
    static func of(_ pid: pid_t) -> Int32? {
        var threads = [UInt64](repeating: 0, count: 64)
        let bytes = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, &threads, Int32(threads.count * MemoryLayout<UInt64>.size))
        guard bytes >= Int32(MemoryLayout<UInt64>.size) else { return nil }
        var info = proc_threadinfo()
        let size = Int32(MemoryLayout<proc_threadinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTHREADINFO, threads[0], &info, size) == size else { return nil }
        return info.pth_priority
    }

    /// What a child spawned at `.default` reads: what a plain `posix_spawn` child of the test process reads, default (31)
    /// unless the test process runs under a utility QoS clamp (`XCSLOT_QOS=utility`), which no descendant can lift.
    static func expectedDefault() async throws -> Int32 {
        let pid = try TestSpawn.spawn(["/bin/sleep", "30"])
        let probed = of(pid)
        kill(pid, SIGKILL)
        _ = await reapChild(pid)
        return try #require(probed, "couldn't read a plain child's priority")
    }
}
