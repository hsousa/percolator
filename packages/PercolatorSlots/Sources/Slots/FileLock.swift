import Darwin
import Foundation

/// Thin Darwin wrappers. Every fd is `O_CLOEXEC` so a spawned child never inherits a lock. `flock` locks belong to the
/// open file description, so two `open`s of one file contend even inside one process.
enum FileLock {
    static func open(_ path: String, flags: Int32, mode: mode_t = 0o644) throws -> Int32 {
        while true {
            let fd = Darwin.open(path, flags | O_CLOEXEC, mode)
            if fd >= 0 { return fd }
            if errno != EINTR { throw SlotError.system("open \(path)", errno) }
        }
    }

    /// Blocking exclusive lock.
    static func lock(_ fd: Int32) throws {
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw SlotError.system("flock", errno) }
        }
    }

    /// Non-blocking lock (exclusive unless `mode` is `LOCK_SH`): false when another open file description holds it. Any other failure (no flock
    /// support on the filesystem, `ENOLCK`, …) throws, so callers never mistake it for "held" (every ticket would look
    /// live forever) or "free" (live tickets deleted).
    static func tryLock(_ fd: Int32, _ mode: Int32 = LOCK_EX) throws -> Bool {
        while flock(fd, mode | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            return try classifyTryLockFailure(code)
        }
        return true
    }

    /// `EWOULDBLOCK`/`EAGAIN` → false (held elsewhere); anything else throws.
    static func classifyTryLockFailure(_ code: Int32) throws -> Bool {
        guard code == EWOULDBLOCK || code == EAGAIN else { throw SlotError.system("flock", code) }
        return false
    }

    /// Whether a lock on `path` conflicts with a `type` one (`F_RDLCK`: exclusive locks only; `F_WRLCK`: any), without
    /// taking it: `fcntl(F_GETLK)` sees a `flock`. Creates nothing: no file is not locked. nil = unknown (not a regular
    /// file, any error). Never in a process holding a `fcntl` lock on the file (closing the descriptor would drop it).
    static func isLocked(_ path: String, against type: Int32) -> Bool? {
        // O_NONBLOCK: opening a planted FIFO must not block.
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? false : nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        // `l_pid` is -1 for a flock.
        var lock = Darwin.flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(type), l_whence: Int16(SEEK_SET))
        guard fcntl(fd, F_GETLK, &lock) == 0 else { return nil }
        return lock.l_type != Int16(F_UNLCK)
    }

    static func close(_ fd: Int32) {
        _ = Darwin.close(fd)
    }

    /// Releases `fd`'s lock now. Not just a close: a child being spawned holds a copy of the descriptor until its exec, and
    /// the lock with it.
    static func unlockAndClose(_ fd: Int32) {
        flock(fd, LOCK_UN)
        close(fd)
    }

    /// Runs `body` holding `flock(LOCK_EX)` on `path` (created if missing); the lock drops when the fd closes.
    static func withLock<T>(at path: String, _ body: () throws -> T) throws -> T {
        let fd = try open(path, flags: O_RDWR | O_CREAT)
        defer { close(fd) }
        try lock(fd)
        return try body()
    }

    /// Like `withLock`, but polls (`tryLock`, 10 ms) and throws `EWOULDBLOCK` once `wait` seconds pass with it held elsewhere.
    static func withLock<T>(at path: String, waitingAtMost wait: TimeInterval, _ body: () throws -> T) throws -> T {
        let fd = try open(path, flags: O_RDWR | O_CREAT)
        defer { close(fd) }
        let deadline = Date().addingTimeInterval(wait)
        while try !tryLock(fd) {
            guard Date() < deadline else { throw SlotError.system("flock \(path) busy", EWOULDBLOCK) }
            usleep(10_000)
        }
        return try body()
    }

    /// Like `withLock` but never creates `path`: nil when it does not exist (read-only observers must not re-create
    /// what a deleter is removing). Other open failures throw.
    static func withExistingLock<T>(at path: String, _ body: () throws -> T) throws -> T? {
        let fd: Int32
        do {
            fd = try open(path, flags: O_RDWR)
        } catch SlotError.system(_, ENOENT) {
            return nil
        }
        defer { close(fd) }
        try lock(fd)
        return try body()
    }

    static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard var base = buffer.baseAddress else { return }
            var remaining = buffer.count
            while remaining > 0 {
                let written = Darwin.write(fd, base, remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw SlotError.system("write", errno)
                }
                remaining -= written
                base += written
            }
        }
    }
}

/// Store file I/O: size-capped reads (a hostile or garbage file never gets loaded whole) and atomic writes
/// (temp file in the same directory + `rename`).
enum StoreFiles {
    static let maxTicketBytes = 64 * 1024
    static let maxConfigBytes = 64 * 1024
    static let maxSimsBytes = 4 * 1024 * 1024
    /// Temp files start with this prefix; a crashed writer's leftovers are swept when unlocked.
    static let tempPrefix = ".tmp-"

    /// Contents of `url`, or nil when missing, unreadable or larger than `limit`.
    static func read(_ url: URL, limit: Int) -> Data? {
        guard let fd = try? FileLock.open(url.path, flags: O_RDONLY) else { return nil }
        defer { FileLock.close(fd) }
        return read(fd: fd, limit: limit)
    }

    static func read(fd: Int32, limit: Int) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { return data }
            data.append(contentsOf: buffer[0..<count])
            if data.count > limit { return nil }
        }
    }

    /// Creates a locked temp file next to `url` holding `data`, renames it over `url` and returns its still-locked fd.
    static func writeLocked(_ data: Data, to url: URL) throws -> Int32 {
        let temp = url.deletingLastPathComponent().appending(path: "\(tempPrefix)\(url.lastPathComponent)-\(UUID().uuidString)")
        let fd = try FileLock.open(temp.path, flags: O_RDWR | O_CREAT | O_EXCL)
        do {
            try FileLock.lock(fd)
            try FileLock.writeAll(fd, data)
            if Darwin.rename(temp.path, url.path) != 0 { throw SlotError.system("rename \(url.path)", errno) }
            return fd
        } catch {
            _ = Darwin.unlink(temp.path)
            FileLock.close(fd)
            throw error
        }
    }

    static func writeAtomically(_ data: Data, to url: URL) throws {
        FileLock.close(try writeLocked(data, to: url))
    }

    /// Entry names of `dir`; a missing directory is empty, any other failure throws (an unreadable directory must not
    /// look like an empty pool).
    static func list(
        _ dir: URL, next: (UnsafeMutablePointer<DIR>) -> UnsafeMutablePointer<dirent>? = { readdir($0) }
    ) throws -> [String] {
        guard let stream = opendir(dir.path) else {
            if errno == ENOENT { return [] }
            throw SlotError.system("opendir \(dir.path)", errno)
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            // readdir returns NULL at the end and on error; only errno (cleared first) tells them apart.
            errno = 0
            guard let entry = next(stream) else {
                if errno != 0 { throw SlotError.system("readdir \(dir.path)", errno) }
                return names
            }
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name != ".", name != ".." { names.append(name) }
        }
    }

    /// Deletes `.tmp-*` leftovers in `dir` that no writer holds locked (writers lock temp files until the rename).
    /// Call under the lock that guards writes into `dir`.
    static func sweepTemps(in dir: URL) throws {
        for name in try list(dir) where name.hasPrefix(tempPrefix) {
            let path = dir.appending(path: name).path
            if try !Liveness.flock.isLive(path: path, pid: 0) { _ = Darwin.unlink(path) }
        }
    }

    static func createDirectory(_ url: URL) throws {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw SlotError.system("mkdir \(url.path): \(error.localizedDescription)", EIO)
        }
    }
}
