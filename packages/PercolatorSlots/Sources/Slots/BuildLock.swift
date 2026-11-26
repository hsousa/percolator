import Darwin

/// Who holds a build folder's `build.db` locked (#1009): a build outside the queue (Xcode.app, `XCSLOT_DISABLE=1`, a tool
/// that bypasses the shims) on a folder a ticket is about to build in. `fcntl(F_GETLK)` takes nothing and costs
/// microseconds (`lsof`: ~1 s, and it counts an idle open file, which must not block).
public enum BuildLock {
    /// SQLite's lock bytes (`PENDING_BYTE`, `RESERVED_BYTE`, the shared range).
    private static let pendingByte: off_t = 0x4000_0000
    private static let lockBytes: off_t = 512

    /// The pid holding a write lock on a database under `folder`; nil = free or unknown (no database, not a regular file,
    /// any error: fail open). Readers don't count. Never reports this process's own locks; never call it in a process
    /// that holds one on these files (closing our fd would drop it).
    public static func holder(folder: String) -> Int32? { holder(folder: folder, writer: writer(of:)) }

    static func holder(folder: String, writer: (String) -> Int32?) -> Int32? {
        // A loop, not `lazy.compactMap(_:).first`: that probes the hit twice and traps if the lock went in between.
        for database in [BuildState.swiftBuildDatabase, BuildState.nativeBuildDatabase, BuildState.xcodeBuildDatabase] {
            if let pid = writer(folder + "/" + database) { return pid }
        }
        return nil
    }

    private static func writer(of path: String) -> Int32? {
        // O_NONBLOCK: opening a planted FIFO must not block.
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        // Asking as a reader: only a write lock conflicts.
        var lock = flock(l_start: pendingByte, l_len: lockBytes, l_pid: 0, l_type: Int16(F_RDLCK), l_whence: Int16(SEEK_SET))
        guard fcntl(fd, F_GETLK, &lock) == 0, lock.l_type != Int16(F_UNLCK), lock.l_pid > 0 else { return nil }
        return lock.l_pid
    }
}
