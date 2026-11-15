import Dispatch
import Foundation
import PercolatorProtocol
import Synchronization

/// One `slots.follow` (#706): the snapshot, then `next()` per delta. Pull-based: the server's send loop asks for the next
/// delta only once the previous one is sent, so a slow connection never buffers deltas. `next()` waits for the watcher
/// to report a change, reads on `io`, and paces itself: after a delta it sleeps `batch` on `clock` first (<= 4/s at
/// 250 ms; changes meanwhile coalesce into the next read). Ends (nil) after the delta carrying `ended`, on `stop()` or
/// on cancellation. One consumer at a time.
final class SlotTimelineFollow: @unchecked Sendable {
    let snapshot: SlotTimelineSnapshot
    private let dir: URL
    private let io: DispatchQueue
    private let clock: any Clock<Duration>
    private let batch: Duration
    private let watcher: TimelineWatcher?
    private let changed: AsyncStream<Void>.Continuation
    private let onStop: @Sendable () -> Void
    // Touched only by the one consumer.
    private var changes: AsyncStream<Void>.Iterator
    private var cursor: SlotTimelineFiles.Cursor
    private var ended: Bool
    private var paced = false
    private let stopped = Mutex(false)

    init(
        snapshot: SlotTimelineSnapshot, cursor: SlotTimelineFiles.Cursor, dir: URL, io: DispatchQueue, clock: any Clock<Duration>,
        batch: Duration, watcher: TimelineWatcher?, changes: AsyncStream<Void>, changed: AsyncStream<Void>.Continuation,
        onStop: @escaping @Sendable () -> Void
    ) {
        self.snapshot = snapshot
        self.cursor = cursor
        self.dir = dir
        self.io = io
        self.clock = clock
        self.batch = batch
        self.watcher = watcher
        self.changes = changes.makeAsyncIterator()
        self.changed = changed
        self.onStop = onStop
        ended = snapshot.ended
        if ended { stop() }
    }

    /// The next non-empty delta (or the final `ended` one); nil once ended, stopped or cancelled.
    func next() async -> SlotTimelineDelta? {
        while !ended, !Task.isCancelled, !stopped.withLock({ $0 }) {
            if paced {
                do { try await clock.sleep(for: batch) } catch { return nil }
                paced = false
            }
            guard await changes.next() != nil else { return nil }
            let (dir, jobID, cursor) = (dir, snapshot.jobID, cursor)
            let read = await withCheckedContinuation { continuation in
                io.async { continuation.resume(returning: SlotTimelineFiles.delta(dir, jobID: jobID, after: cursor)) }
            }
            self.cursor = read.cursor
            if read.more { changed.yield() }
            if read.delta.ended == true {
                ended = true
                stop()
                return read.delta
            }
            if !read.delta.events.isEmpty || !read.delta.samples.isEmpty || !read.delta.lines.isEmpty || read.delta.skipped == true {
                paced = true
                return read.delta
            }
        }
        return nil
    }

    /// Stops the watch; a waiting `next()` returns nil. Idempotent.
    func stop() {
        guard stopped.withLock({ was in
            defer { was = true }
            return !was
        }) else { return }
        watcher?.stop()
        changed.finish()
        onStop()
    }
}
