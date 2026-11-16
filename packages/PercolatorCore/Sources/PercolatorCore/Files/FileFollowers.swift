import Darwin
import Foundation
import PercolatorProtocol

/// `files.watch` (#474): follows single files, workspace or not, with one watch per file shared by every follower. The
/// watch is on the file's folder, filtered to the file (FSEvents can't watch a file that a save renames over). Any event
/// starts a `coalesce` window, then the file's stamp (device, inode, size, modification time; `lstat`, never following a
/// symlink) decides: missing -> present `created`, present -> missing `deleted`, another stamp `modified`, the same nothing.
/// A watch FSEvents refused is polled every `pollInterval`. The last follower gone stops the watch.
actor FileFollowers {
    private final class Entry {
        /// Tells this entry from a later one for the same file (a stamp taken off the actor lands only on its own).
        let id = UUID()
        let url: URL
        var handle: (any FileWatchHandle)?
        var stamp: String?
        var followers: [UUID: (session: SessionID, continuation: AsyncStream<FileChange>.Continuation)] = [:]
        var check: Task<Void, Never>?
        var poll: Task<Void, Never>?

        init(url: URL) {
            self.url = url
        }
    }

    private let watching: any FileWatching
    private let clock: any Clock<Duration>
    private let coalesce: Duration
    private let pollInterval: Duration
    private var entries: [String: Entry] = [:]
    private var shuttingDown = false

    init(
        watching: any FileWatching = FSEventsWatching(), clock: any Clock<Duration> = ContinuousClock(),
        coalesce: Duration = .milliseconds(200), pollInterval: Duration = .seconds(10)
    ) {
        self.watching = watching
        self.clock = clock
        self.coalesce = coalesce
        self.pollInterval = pollInterval
    }

    /// Changes to the file at `url` (canonical, as FSEvents reports paths) from now on, for `session` (`end(session:)`).
    /// After `shutdown` the stream ends at once. The first follower of a file waits for its first stamp (the baseline).
    /// A trailing slash (a resolved URL with a directory hint, #476) is dropped: FSEvents reports the plain path.
    func follow(_ given: URL, session: SessionID) async -> AsyncStream<FileChange> {
        let (stream, continuation) = AsyncStream.makeStream(of: FileChange.self, bufferingPolicy: .bufferingNewest(4))
        let key = Self.key(given)
        let url = URL(filePath: key, directoryHint: .notDirectory)
        if entries[key] == nil, !shuttingDown {
            let baseline = await Self.stamp(url)
            // Another follower may have started it meanwhile.
            if entries[key] == nil, !shuttingDown { start(url, key: key, stamp: baseline) }
        }
        // The stream starts off this actor (#563): a caller reading the file after this returns misses no change.
        await entries[key]?.handle?.started()
        guard !shuttingDown, let entry = entries[key] else {
            continuation.finish()
            return stream
        }
        let id = UUID()
        entry.followers[id] = (session, continuation)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.drop(id, from: key) }
        }
        return stream
    }

    /// Ends every follower `session` holds (archived, deleted).
    func end(session: SessionID) {
        for (key, entry) in entries {
            for (id, follower) in entry.followers where follower.session == session {
                entry.followers[id] = nil
                follower.continuation.finish()
            }
            if entry.followers.isEmpty { stop(key) }
        }
    }

    /// Sessions with a follower (for archive sweeps).
    func sessions() -> Set<SessionID> {
        Set(entries.values.flatMap { $0.followers.values.map(\.session) })
    }

    /// Files watched now (for tests).
    var followedCount: Int { entries.count }

    /// A coalesce window is open (for tests).
    var isChecking: Bool { entries.values.contains { $0.check != nil } }

    func shutdown() {
        shuttingDown = true
        for key in Array(entries.keys) {
            let followers = entries[key]?.followers.values.map(\.continuation) ?? []
            stop(key)
            for continuation in followers { continuation.finish() }
        }
    }

    private func start(_ url: URL, key: String, stamp: String?) {
        let entry = Entry(url: url)
        entry.stamp = stamp
        entries[key] = entry
        let handle = watching.watch(
            url.deletingLastPathComponent(), isRelevant: { $0 == key },
            onChange: { [weak self] in Task { await self?.changed(key) } }
        )
        entry.handle = handle
        if !handle.isWatching {
            let clock = clock, interval = pollInterval
            entry.poll = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await clock.sleep(for: interval) } catch { return }
                    await self?.changed(key)
                }
            }
        }
    }

    private func stop(_ key: String) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        entry.handle?.stop()
        entry.check?.cancel()
        entry.poll?.cancel()
    }

    private func drop(_ id: UUID, from key: String) {
        guard let entry = entries[key] else { return }
        entry.followers[id] = nil
        if entry.followers.isEmpty { stop(key) }
    }

    /// Something near the file changed: compare once the coalesce window has passed.
    private func changed(_ key: String) {
        guard let entry = entries[key], entry.check == nil else { return }
        let clock = clock, delay = coalesce
        entry.check = Task { [weak self] in
            do { try await clock.sleep(for: delay) } catch { return }
            await self?.compare(key)
        }
    }

    /// The stamp is taken off the actor (a hung volume must not stall every watch); it lands only on the entry it was
    /// taken for (`Entry.id`), never on a later one for the same file.
    private func compare(_ key: String) async {
        guard let started = entries[key] else { return }
        started.check = nil
        let id = started.id
        let now = await Self.stamp(started.url)
        guard let entry = entries[key], entry.id == id else { return }
        let change: FileChange
        switch (entry.stamp, now) {
        case (nil, nil): return
        case (nil, _?): change = .created
        case (_?, nil): change = .deleted
        case let (before?, after?):
            guard before != after else { return }
            change = .modified
        }
        entry.stamp = now
        for follower in entry.followers.values { follower.continuation.yield(change) }
    }

    /// The path a file is followed by: `url`'s, without trailing slashes (never the root's own).
    static func key(_ url: URL) -> String {
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// The file's `FileReader.stamp` (`lstat`: a symlink is stamped, never followed); nil when missing. On the I/O queue
    /// (`BlockingIO`): a stalled `lstat` parks that thread, never the actor or the cooperative pool. Not cancellable: a
    /// stamp dropped for cancellation would read as "missing" (a false `.deleted`).
    static func stamp(_ url: URL) async -> String? {
        await withCheckedContinuation { continuation in
            BlockingIO.queue.async {
                var info = stat()
                let found = lstat(url.path(percentEncoded: false), &info) == 0
                continuation.resume(returning: found ? FileReader.stamp(info) : nil)
            }
        }
    }
}
