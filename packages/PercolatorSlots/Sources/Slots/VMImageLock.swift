import Foundation
import Synchronization

/// `<folder>/<image>.lock`: `vm test` holds it shared while it has a clone of the image; building or deleting the
/// image takes it exclusively. Never unlinked. Host-level (ADR 0030): Tart's images are shared by every store.
public final class VMImageLock: Sendable {
    public static let folderVariable = "XCSLOT_VM_IMAGES_DIR"

    private let descriptor: Mutex<Int32?>

    private init(_ descriptor: Int32) { self.descriptor = Mutex(descriptor) }

    deinit { release() }

    /// The default store's `vm-images` whatever `XCSLOT_HOME` is: where older binaries (one shared store) lock too, so
    /// both versions still exclude each other. `XCSLOT_VM_IMAGES_DIR` (tests) moves it. Also holds a build's `.pulled`
    /// record and its `.d` build folder key.
    public static func folder(environment: [String: String]) -> URL {
        if let folder = environment[folderVariable], !folder.isEmpty { return URL(fileURLWithPath: folder, isDirectory: true) }
        return SlotStore.defaultRoot(environment: [:]).appending(path: "vm-images", directoryHint: .isDirectory)
    }

    /// Nil when somebody else holds it in a conflicting mode; any I/O failure throws. Never blocks on the lock.
    public static func acquire(folder: URL, image: String, shared: Bool) throws -> VMImageLock? {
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
