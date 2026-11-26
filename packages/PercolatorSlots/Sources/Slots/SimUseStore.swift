import Darwin
import Foundation
import Synchronization

/// Which simulators a running daemon holds or shows (#1029): `<root>/uses/<UDID>.lock`, shared flock = in use, exclusive
/// = being shut down. The kernel drops a dead daemon's locks; lock files are never unlinked.
public struct SimUseStore: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    private var directory: URL { root.appending(path: "uses", directoryHint: .isDirectory) }

    /// Upper case, so every spelling of a udid is one file. nil when it names none.
    private func lockPath(_ udid: String) -> String? {
        guard !udid.isEmpty, !udid.contains("/") else { return nil }
        return directory.appending(path: "\(udid.uppercased()).lock").path
    }

    /// Marks `udid` as in use until the lock is released; nil while another holder claims it.
    public func share(udid: String) throws -> SimUseLock? { try lock(udid, LOCK_SH) }

    /// `udid` exclusively, until released; nil while anyone shares or claims it.
    public func claim(udid: String) throws -> SimUseLock? { try lock(udid, LOCK_EX) }

    /// Whether anyone (this process too) shares or claims `udid`, without taking the lock; nil = unknown, which callers
    /// treat as used. Creates nothing.
    public func isUsed(udid: String) -> Bool? {
        guard let path = lockPath(udid) else { return nil }
        // Asking as a writer: a shared lock conflicts too.
        return FileLock.isLocked(path, against: F_WRLCK)
    }

    private func lock(_ udid: String, _ mode: Int32) throws -> SimUseLock? {
        guard let path = lockPath(udid) else { throw SlotError.system("simulator udid \(udid)", EINVAL) }
        try StoreFiles.createDirectory(directory)
        let fd = try FileLock.open(path, flags: O_RDWR | O_CREAT | O_NONBLOCK | O_NOFOLLOW)
        do {
            guard try FileLock.tryLock(fd, mode) else {
                FileLock.close(fd)
                return nil
            }
        } catch {
            FileLock.close(fd)
            throw error
        }
        return SimUseLock(fd)
    }
}

/// A held use lock; released by `release()` or when dropped.
public final class SimUseLock: Sendable {
    private let descriptor: Mutex<Int32?>

    init(_ descriptor: Int32) { self.descriptor = Mutex(descriptor) }

    deinit { release() }

    public func release() {
        descriptor.withLock { held in
            if let descriptor = held {
                // Not just a close: a child being spawned holds a copy of the descriptor until its exec.
                flock(descriptor, LOCK_UN)
                FileLock.close(descriptor)
            }
            held = nil
        }
    }
}
