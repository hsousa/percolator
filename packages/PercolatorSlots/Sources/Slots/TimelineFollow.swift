import Dispatch
import Foundation
import SlotsClient
import Synchronization

/// One followed timeline (ADR 0013, #1059): `xcslot follow`'s engine, and the daemon's in-process fallback. The watch
/// (`TimelineWatcher`) is armed BEFORE the first read (#615), so no write after it is missed. Pull-based: `next()` waits
/// for a change, reads on its own queue, and paces itself: after a delta it sleeps `batch` on `clock` first (<= 4/s at
/// 250 ms; changes meanwhile coalesce into the next read). A writer gone without an ending event is noticed by the
/// watcher's poll (its `.lock` free) and ends the timeline without an exit. Ends (nil) after the delta carrying `ended`,
/// on `stop()` or on cancellation. One consumer at a time.
public final class TimelineFollow: @unchecked Sendable {
    public static let batch: Duration = .milliseconds(250)
    public static let pollInterval: Duration = .seconds(2)

    /// The first answer: nil when resumed (`after`), whose first `next()` reads at once.
    public let snapshot: SlotsTimelineSnapshot?
    public let jobID: String
    private let dir: URL
    private let io = DispatchQueue(label: "xcslot.timeline-follow")
    private let clock: any Clock<Duration>
    private let batch: Duration
    private let watcher: TimelineWatcher
    private let changed: AsyncStream<Void>.Continuation
    // Touched only by the one consumer.
    private var changes: AsyncStream<Void>.Iterator
    private var cursor: TimelineCursor
    private var ended: Bool
    private var paced = false
    private let stopped = Mutex(false)

    /// Follows `dir` (job `jobID`) from its start (a snapshot) or after `cursor`.
    public static func start(
        dir: URL, jobID: String, after cursor: TimelineCursor? = nil, pollInterval: Duration = pollInterval,
        clock: any Clock<Duration> = ContinuousClock(), batch: Duration = batch
    ) async -> TimelineFollow {
        let (changes, changed) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        // Armed BEFORE the first read: an append between the read and a later arming would raise no event (#615).
        let watcher = TimelineWatcher(dir: dir, interval: pollInterval) { changed.yield() }
        await watcher.armed()
        let io = DispatchQueue(label: "xcslot.timeline-follow.start")
        if let cursor {
            // Read at once: anything written since the cursor raised no event here.
            changed.yield()
            return TimelineFollow(
                snapshot: nil, jobID: jobID, cursor: cursor, ended: false, dir: dir, clock: clock, batch: batch, watcher: watcher,
                changes: changes, changed: changed
            )
        }
        let (snapshot, start, more) = await withCheckedContinuation { continuation in
            io.async { continuation.resume(returning: TimelineRead.snapshot(dir, jobID: jobID)) }
        }
        // Records past the snapshot's read cap: read them without waiting for a change.
        if more { changed.yield() }
        return TimelineFollow(
            snapshot: snapshot, jobID: jobID, cursor: start, ended: snapshot.ended, dir: dir, clock: clock, batch: batch,
            watcher: watcher, changes: changes, changed: changed
        )
    }

    private init(
        snapshot: SlotsTimelineSnapshot?, jobID: String, cursor: TimelineCursor, ended: Bool, dir: URL, clock: any Clock<Duration>,
        batch: Duration, watcher: TimelineWatcher, changes: AsyncStream<Void>, changed: AsyncStream<Void>.Continuation
    ) {
        self.snapshot = snapshot
        self.jobID = jobID
        self.cursor = cursor
        self.dir = dir
        self.clock = clock
        self.batch = batch
        self.watcher = watcher
        self.changes = changes.makeAsyncIterator()
        self.changed = changed
        self.ended = ended
        if ended { stop() }
    }

    /// The next non-empty delta (or the final `ended` one); nil once ended, stopped or cancelled.
    public func next() async -> SlotsTimelineDelta? {
        while !ended, !Task.isCancelled, !stopped.withLock({ $0 }) {
            if paced {
                do { try await clock.sleep(for: batch) } catch { return nil }
                paced = false
            }
            guard await changes.next() != nil else { return nil }
            let (dir, jobID, cursor) = (dir, jobID, cursor)
            let read = await withCheckedContinuation { continuation in
                io.async { continuation.resume(returning: TimelineRead.delta(dir, jobID: jobID, after: cursor)) }
            }
            self.cursor = read.cursor
            if read.more { changed.yield() }
            if read.delta.ended == true {
                ended = true
                stop()
                return read.delta
            }
            if !read.delta.isEmpty {
                paced = true
                return read.delta
            }
        }
        return nil
    }

    /// Stops the watch; a waiting `next()` returns nil. Idempotent.
    public func stop() {
        guard stopped.withLock({ was in
            defer { was = true }
            return !was
        }) else { return }
        watcher.stop()
        changed.finish()
    }
}
