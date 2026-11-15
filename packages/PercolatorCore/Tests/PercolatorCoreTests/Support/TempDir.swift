import Foundation
import Synchronization
@testable import PercolatorCore

/// A short, symlink-resolved scratch directory: `<TestRoot>/xxxxxxxx`, so one a test never removes still goes with the
/// run's root (#607). Short on purpose: Unix socket paths must stay under 104 bytes.
struct TempDir {
    let url: URL

    init() throws {
        let name = UUID().uuidString.prefix(8).lowercased()
        let raw = TestRoot.url.appending(path: name, directoryHint: .isDirectory)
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
/// directory still queued when the process ends goes with the run root (`scripts/test.sh` reaps it, else `atexit`).
final class TempDirTrash: Sendable {
    /// The run's trash: every `TempDir.remove` and fake-executable sweep.
    static let shared = TempDirTrash { try? FileManager.default.removeItem(at: $0) }

    private struct Waiter {
        let url: URL
        let continuation: CheckedContinuation<Void, Never>
    }

    private struct State {
        var pending: [URL] = []
        /// Being deleted right now.
        var current: URL?
        var waiters: [UUID: Waiter] = [:]
    }

    private let state = Mutex(State())
    private let wake = DispatchSemaphore(value: 0)
    private let remove: @Sendable (URL) -> Void

    /// `remove` runs on the trash's own thread, one directory at a time. A trash never ends its thread: tests make one
    /// only to drive the order with a held `remove`.
    init(remove: @escaping @Sendable (URL) -> Void) {
        self.remove = remove
        Thread.detachNewThread { [self] in drain() }
    }

    /// Moves `url` aside (one rename) and queues it; the moved-aside path, or `url` itself when it was already gone.
    @discardableResult static func discard(_ url: URL) -> URL {
        // A sibling name: same volume, so the rename is atomic and never copies.
        let doomed = url.deletingLastPathComponent().appending(path: ".trash-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        guard rename(url.path, doomed.path) == 0 else {
            // Already gone: nothing to delete, and never queue the path itself (a test may recreate it meanwhile).
            // Any other failure: delete it here, as before.
            if errno != ENOENT { try? FileManager.default.removeItem(at: url) }
            return url
        }
        shared.enqueue(doomed)
        return doomed
    }

    func enqueue(_ url: URL) {
        state.withLock { $0.pending.append(url) }
        wake.signal()
    }

    var waiterCount: Int { state.withLock { $0.waiters.count } }

    /// Returns once `url` is deleted (at once if it isn't queued), or once the caller is cancelled. `url` goes next, ahead
    /// of the rest of the queue: mid-run that is every finished test's scratch dirs, over a minute of deletes under load
    /// (#663).
    func waitUntilDeleted(_ url: URL) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let done = state.withLock { state in
                    // Checked under the lock `onCancel` takes: a cancellation before this point leaves nothing to resume.
                    guard !Task.isCancelled, state.pending.contains(url) || state.current == url else { return true }
                    state.waiters[id] = Waiter(url: url, continuation: continuation)
                    return false
                }
                if done { continuation.resume() }
            }
        } onCancel: {
            state.withLock { $0.waiters.removeValue(forKey: id) }?.continuation.resume()
        }
    }

    private func drain() {
        while true {
            wake.wait()
            while let url = next() {
                remove(url)
                let finished = state.withLock { state in
                    state.current = nil
                    let ids = state.waiters.filter { $0.value.url == url }.map(\.key)
                    return ids.compactMap { state.waiters.removeValue(forKey: $0) }
                }
                finished.forEach { $0.continuation.resume() }
            }
        }
    }

    /// A waited-for directory first, else the oldest.
    private func next() -> URL? {
        state.withLock { state in
            let wanted = Set(state.waiters.values.map(\.url))
            guard let index = state.pending.firstIndex(where: wanted.contains) ?? state.pending.indices.first else { return nil }
            let url = state.pending.remove(at: index)
            state.current = url
            return url
        }
    }
}
