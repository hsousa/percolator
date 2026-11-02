import Foundation
import os
import PercolatorProtocol
import Synchronization

/// One FSEvents stream per session, shared by `DiffService` and `FileService` (#226): the first `acquire` starts it,
/// the last `release` stops it, every listener gets every batch. The first acquirer's root and git dirs are used (both
/// services pass the same ones). `GitStatusService` keeps its own watch.
///
/// Each session's entry has a generation: a stream started for one generation is installed only into that same entry
/// and its events reach only that entry's listeners, so a stream still starting when its entry was released (and maybe
/// replaced by a newer acquire) is stopped and never heard.
///
/// A stream FSEvents refused (`isWatching == false`) is kept like a live one until the last release: its listeners just
/// hear nothing (logged), and the next acquire after that tries again.
final class SessionWatches: Sendable {
    typealias Listener = @Sendable (FileEvents) -> Void

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "watch")

    private struct Entry {
        let generation = UUID()
        var listeners: [UUID: Listener] = [:]
        var handle: (any FileWatchHandle)?
    }

    private let watching: any FileWatching
    private let entries = Mutex<[SessionID: Entry]>([:])

    init(watching: any FileWatching = FSEventsWatching()) {
        self.watching = watching
    }

    /// Adds `listener` to the session's stream, starting it if there is none. Balance with `release`. `token` is a test
    /// seam (a test releases it while the stream is still starting); callers use the default.
    func acquire(
        _ session: SessionID, token: UUID = UUID(), root: URL, gitDirs: [URL], sharedGitDirs: [URL], listener: @escaping Listener
    ) -> UUID {
        let starting = entries.withLock { entries -> UUID? in
            let isNew = entries[session] == nil
            entries[session, default: Entry()].listeners[token] = listener
            return isNew ? entries[session]?.generation : nil
        }
        guard let generation = starting else { return token }
        // Started and stopped outside the lock: `stop()` waits for a callback that may itself be waiting for the lock.
        let handle = watching.watch(root, gitDirs: gitDirs, sharedGitDirs: sharedGitDirs) { [weak self] events in
            self?.deliver(events, for: session, generation: generation)
        }
        if !handle.isWatching {
            Self.logger.error("Couldn't watch \(session, privacy: .public): no live diff or files updates for it")
        }
        let installed = entries.withLock { entries -> Bool in
            // Released meanwhile (entry gone or replaced by a newer generation): this stream is nobody's.
            guard entries[session]?.generation == generation, entries[session]?.handle == nil else { return false }
            entries[session]?.handle = handle
            return true
        }
        if !installed { handle.stop() }
        return token
    }

    /// Removes the listener `token`; the last one stops the session's stream. Unknown tokens are ignored.
    func release(_ session: SessionID, token: UUID) {
        let stopping = entries.withLock { entries -> (any FileWatchHandle)? in
            guard var entry = entries[session], entry.listeners.removeValue(forKey: token) != nil else { return nil }
            guard entry.listeners.isEmpty else {
                entries[session] = entry
                return nil
            }
            entries[session] = nil
            return entry.handle
        }
        stopping?.stop()
    }

    /// Sessions with a live stream (for tests).
    var count: Int { entries.withLock { $0.count } }

    private func deliver(_ events: FileEvents, for session: SessionID, generation: UUID) {
        let listeners = entries.withLock { entries -> [Listener] in
            guard let entry = entries[session], entry.generation == generation else { return [] }
            return Array(entry.listeners.values)
        }
        for listener in listeners { listener(events) }
    }
}
