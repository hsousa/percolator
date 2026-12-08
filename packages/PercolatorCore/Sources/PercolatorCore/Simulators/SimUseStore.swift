import Darwin
import Foundation
import Synchronization

/// Which simulators a running daemon of this home holds or shows (#1029): `<home>/simulators/uses/<UDID>.lock`, shared
/// flock = in use, exclusive = being shut down or deleted. Daemon state (ADR 0030): xcslot never reads it. The kernel
/// drops a dead daemon's locks; lock files are never unlinked. Blocking: off the cooperative pool.
struct SimUseStore: Sendable {
    struct Failure: Error, Sendable, CustomStringConvertible {
        var what: String
        var code: Int32
        var description: String { "\(what): \(String(cString: strerror(code)))" }
    }

    let root: URL

    private var directory: URL { root.appending(path: "uses", directoryHint: .isDirectory) }

    /// Upper case, so every spelling of a udid is one file. nil when it names none.
    private func lockPath(_ udid: String) -> String? {
        guard !udid.isEmpty, !udid.contains("/"), udid != ".", udid != ".." else { return nil }
        return directory.appending(path: "\(udid.uppercased()).lock").path
    }

    /// Marks `udid` as in use until the lock is released; nil while another holder claims it.
    func share(udid: String) throws -> SimUseLock? { try lock(udid, LOCK_SH) }

    /// `udid` exclusively, until released; nil while anyone shares or claims it.
    func claim(udid: String) throws -> SimUseLock? { try lock(udid, LOCK_EX) }

    /// Whether anyone (this process too) shares or claims `udid`, without taking the lock (`fcntl(F_GETLK)` sees a
    /// flock); nil = unknown, which callers treat as used. Creates nothing.
    func isUsed(udid: String) -> Bool? {
        guard let path = lockPath(udid) else { return nil }
        // O_NONBLOCK: opening a planted FIFO must not block.
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? false : nil }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        // Asking as a writer: a shared lock conflicts too.
        var lock = Darwin.flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
        guard fcntl(fd, F_GETLK, &lock) == 0 else { return nil }
        return lock.l_type != Int16(F_UNLCK)
    }

    private func lock(_ udid: String, _ mode: Int32) throws -> SimUseLock? {
        guard let path = lockPath(udid) else { throw Failure(what: "simulator udid \(udid)", code: EINVAL) }
        // A failure shows as the open's.
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var fd: Int32
        repeat { fd = Darwin.open(path, O_RDWR | O_CREAT | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o644) } while fd < 0 && errno == EINTR
        guard fd >= 0 else { throw Failure(what: "open \(path)", code: errno) }
        while flock(fd, mode | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            let code = errno
            Darwin.close(fd)
            if code == EWOULDBLOCK { return nil }
            throw Failure(what: "flock \(path)", code: code)
        }
        return SimUseLock(fd)
    }
}

/// A held use lock; released by `release()` or when dropped.
final class SimUseLock: Sendable {
    private let descriptor: Mutex<Int32?>

    init(_ descriptor: Int32) { self.descriptor = Mutex(descriptor) }

    deinit { release() }

    var isHeld: Bool { descriptor.withLock { $0 != nil } }

    func release() {
        descriptor.withLock { held in
            if let descriptor = held {
                // Not just a close: a child being spawned holds a copy of the descriptor until its exec.
                flock(descriptor, LOCK_UN)
                Darwin.close(descriptor)
            }
            held = nil
        }
    }
}
