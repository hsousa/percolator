import Foundation
import Synchronization

/// `<store>/vm-images/<image>.lock`: `vm test` holds it shared while it has a clone of the image; building or deleting the
/// image takes it exclusively. Never unlinked.
public final class VMImageLock: Sendable {
    private let descriptor: Mutex<Int32?>

    private init(_ descriptor: Int32) { self.descriptor = Mutex(descriptor) }

    deinit { release() }

    /// Nil when somebody else holds it in a conflicting mode; any I/O failure throws. Never blocks on the lock.
    public static func acquire(root: URL, image: String, shared: Bool) throws -> VMImageLock? {
        let folder = root.appending(path: "vm-images", directoryHint: .isDirectory)
        try StoreFiles.createDirectory(folder)
        let fd = try FileLock.open(folder.appending(path: "\(image).lock").path, flags: O_RDWR | O_CREAT)
        do {
            guard try FileLock.tryLock(fd, shared ? LOCK_SH : LOCK_EX) else {
                FileLock.close(fd)
                return nil
            }
        } catch {
            FileLock.close(fd)
            throw error
        }
        return VMImageLock(fd)
    }

    public func release() {
        descriptor.withLock { fd in
            if let held = fd { FileLock.unlockAndClose(held) }
            fd = nil
        }
    }
}
