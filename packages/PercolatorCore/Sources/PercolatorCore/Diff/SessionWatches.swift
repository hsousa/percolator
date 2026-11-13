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
/// A stream FSEvents refused (`isWatching == false`) is kept like a live one until the last release and polled (#253):
/// every `pollInterval` its listeners hear `FileEvents(paths: [], rescan: true)` (Diff recomputes, Files re-lists), for
/// that generation only; the poll is cancelled at the last release (and ends on its own at the first tick that finds its
/// generation gone), and the next acquire after that tries FSEvents again.
final class SessionWatches: Sendable {
    typealias Listener = @Sendable (FileEvents) -> Void

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "watch")

    private struct Entry {
        let generation = UUID()
        var listeners: [UUID: Listener] = [:]
        var handle: (any FileWatchHandle)?
        /// Polls a refused stream; cancelled at the last release, ends on its own once this entry is gone.
        var poll: Task<Void, Never>?
    }

    private let watching: any FileWatching
    private let entries = Mutex<[SessionID: Entry]>([:])
    private let pollInterval: Duration
    private let polls = Atomic<Int>(0)

    init(watching: any FileWatching = FSEventsWatching(), pollInterval: Duration = .seconds(10)) {
        self.watching = watching
        self.pollInterval = pollInterval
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
        // The FSEvents stream is started and stopped outside the lock: `stop()` waits for a callback that may itself be
        // waiting for the lock.
        let handle = watching.watch(root, gitDirs: gitDirs, sharedGitDirs: sharedGitDirs) { [weak self] events in
            self?.deliver(events, for: session, generation: generation)
        }
        let refused = !handle.isWatching
        let installed = entries.withLock { entries -> Bool in
            // Released meanwhile (entry gone or replaced by a newer generation): this stream is nobody's.
            guard entries[session]?.generation == generation, entries[session]?.handle == nil else { return false }
            entries[session]?.handle = handle
            // Started under the lock so a release can't miss it (creating a task doesn't block).
            if refused { entries[session]?.poll = poll(session, generation: generation) }
            return true
        }
        if !installed {
            handle.stop()
        } else if refused {
            Self.logger.error("Couldn't watch \(session, privacy: .public): polling its diff and files every \(self.pollInterval, privacy: .public)")
        }
        return token
    }

    private func poll(_ session: SessionID, generation: UUID) -> Task<Void, Never> {
        let interval = pollInterval
        polls.add(1, ordering: .relaxed)
        return Task { [weak self] in
            defer { self?.polls.subtract(1, ordering: .relaxed) }
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                // Gone without a last release: nothing left to poll for.
                guard !Task.isCancelled, let self else { return }
                // Its entry is gone or replaced (a missed cancel must not leak a task waking forever).
                guard self.deliver(FileEvents(paths: [], rescan: true), for: session, generation: generation) else { return }
            }
        }
    }

    /// Returns once the session's stream runs (it starts off the caller's thread, #563), so a read after this misses no
    /// change; at once without an entry. A concurrent first `acquire` installs its handle right after `watch` returns.
    func ready(_ session: SessionID) async {
        while true {
            let (exists, handle) = entries.withLock { ($0[session] != nil, $0[session]?.handle) }
            if let handle {
                await handle.started()
                return
            }
            // Rare (two services subscribing the same session at once) and short (`watch` doesn't wait for fseventsd).
            guard exists, (try? await Task.sleep(for: .milliseconds(1))) != nil else { return }
        }
    }

    /// Removes the listener `token`; the last one stops the session's stream. Unknown tokens are ignored.
    func release(_ session: SessionID, token: UUID) {
        let stopping = entries.withLock { entries -> Entry? in
            guard var entry = entries[session], entry.listeners.removeValue(forKey: token) != nil else { return nil }
            guard entry.listeners.isEmpty else {
                entries[session] = entry
                return nil
            }
            entries[session] = nil
            return entry
        }
        stopping?.poll?.cancel()
        stopping?.handle?.stop()
    }

    /// Sessions with a live stream (for tests).
    var count: Int { entries.withLock { $0.count } }

    /// Poll tasks still running (for tests): counted from creation until their loop exits.
    var activePolls: Int { polls.load(ordering: .relaxed) }

    /// Hands `events` to the listeners of the session's entry if it is still `generation`; false when it isn't.
    @discardableResult
    private func deliver(_ events: FileEvents, for session: SessionID, generation: UUID) -> Bool {
        let listeners = entries.withLock { entries -> [Listener]? in
            guard let entry = entries[session], entry.generation == generation else { return nil }
            return Array(entry.listeners.values)
        }
        guard let listeners else { return false }
        for listener in listeners { listener(events) }
        return true
    }
}
