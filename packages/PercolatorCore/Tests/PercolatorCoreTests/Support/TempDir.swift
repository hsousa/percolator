import Foundation
import Synchronization
@testable import PercolatorCore

/// A short, symlink-resolved scratch directory: `<run root>/xxxxxxxx` under `scripts/test.sh` (`TestRoot`), else
/// `/private/tmp/percolator-xxxxxxxx`. Short on purpose: Unix socket paths must stay under 104 bytes.
struct TempDir {
    let url: URL

    init() throws {
        let name = UUID().uuidString.prefix(8).lowercased()
        let raw = TestRoot.isRunScoped
            ? TestRoot.url.appending(path: name, directoryHint: .isDirectory)
            : URL(fileURLWithPath: "/tmp/percolator-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        url = raw.canonicalized
    }

    /// Gone from its path at once (one rename), deleted on `TempDirTrash`'s thread: a recursive delete on the cooperative
    /// pool parked 10-13 pool threads in `unlink`/`rmdir` in samples of full runs (#461).
    @discardableResult func remove() -> URL {
        TempDirTrash.discard(url)
    }
}

/// Deletes discarded scratch directories on one dedicated thread, never the cooperative pool or a global queue. A
/// directory still queued when the process ends goes with the run root (`scripts/test.sh` reaps it).
enum TempDirTrash {
    private static let pending = Mutex<[URL]>([])
    private static let wake = DispatchSemaphore(value: 0)
    private static let worker: Void = Thread.detachNewThread { drain() }

    @discardableResult static func discard(_ url: URL) -> URL {
        // A sibling name: same volume, so the rename is atomic and never copies.
        let doomed = url.deletingLastPathComponent().appending(path: ".trash-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        guard rename(url.path, doomed.path) == 0 else {
            // Already gone: nothing to delete, and never queue the path itself (a test may recreate it meanwhile).
            // Any other failure: delete it here, as before.
            if errno != ENOENT { try? FileManager.default.removeItem(at: url) }
            return url
        }
        let target = doomed
        _ = worker
        pending.withLock { $0.append(target) }
        wake.signal()
        return target
    }

    /// Returns once everything discarded so far is deleted (tests of the trash itself).
    static func flush() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            flushes.withLock { $0.append(continuation) }
            _ = worker
            wake.signal()
        }
    }

    private static let flushes = Mutex<[CheckedContinuation<Void, Never>]>([])

    private static func drain() {
        while true {
            wake.wait()
            // Flushes first: whatever was discarded before a flush is in `pending` by the time the flush is.
            let waiting = flushes.withLock { waiting in
                defer { waiting = [] }
                return waiting
            }
            let urls = pending.withLock { urls in
                defer { urls = [] }
                return urls
            }
            for url in urls { try? FileManager.default.removeItem(at: url) }
            waiting.forEach { $0.resume() }
        }
    }
}
