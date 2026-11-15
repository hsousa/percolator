import Foundation
import PercolatorProtocol
import Slots
import Synchronization

/// The live `slots.follow` watches, so shutdown can stop them and tests can count them.
final class TimelineFollows: Sendable {
    private let follows = Mutex<[UUID: SlotTimelineFollow]>([:])

    var count: Int { follows.withLock { $0.count } }

    func add(_ id: UUID, _ follow: SlotTimelineFollow) { follows.withLock { $0[id] = follow } }

    func remove(_ id: UUID) { _ = follows.withLock { $0.removeValue(forKey: id) } }

    func stopAll() {
        let all = follows.withLock { follows in
            defer { follows = [:] }
            return Array(follows.values)
        }
        for follow in all { follow.stop() }
    }
}

/// `slots.follow` / `slots.timelines` (#706, ADR 0013): reads `live/` written by `xcslot`; never writes or prunes it.
extension SlotMonitor {
    func followTimeline(_ jobID: String) async throws -> SlotTimelineFollow {
        guard let (pool, seq) = Self.parseJobID(jobID) else {
            throw ProtocolError(code: .invalidRequest, message: "Malformed job id \(jobID)")
        }
        guard !shuttingDown else { throw ProtocolError(code: .internalError, message: "The daemon is stopping") }
        let live = await resolvedStore().root.appending(path: Timeline.directory, directoryHint: .isDirectory)
        guard let dir = await onTimelineIO({ SlotTimelineFiles.find(live: live, pool: pool, seq: seq) }) else {
            throw ProtocolError(code: .notFound, message: "No timeline for job \(jobID)")
        }
        let (changes, changed) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        // Armed BEFORE the snapshot read: an append between the read and a later arming would raise no event (#615).
        let watcher = TimelineWatcher(dir: dir, interval: pollInterval) { changed.yield() }
        await watcher.armed()
        let (snapshot, cursor, more) = await onTimelineIO { SlotTimelineFiles.snapshot(dir, jobID: jobID) }
        // Records past the snapshot's read cap: read them without waiting for a change.
        if more { changed.yield() }
        let id = UUID(), follows = timelineFollows
        let follow = SlotTimelineFollow(
            snapshot: snapshot, cursor: cursor, dir: dir, io: timelineIO, clock: clock, batch: Self.timelineBatch, watcher: watcher,
            changes: changes, changed: changed, onStop: { follows.remove(id) }
        )
        if !snapshot.ended { follows.add(id, follow) }
        // Stopped meanwhile (shutdown raced the read): end it now.
        if shuttingDown { follow.stop() }
        return follow
    }

    func timelines() async throws -> [SlotTimelineSummary] {
        let live = await resolvedStore().root.appending(path: Timeline.directory, directoryHint: .isDirectory)
        let state = await sessions.snapshot
        return await onTimelineIO {
            var list = SlotTimelineFiles.summaries(live: live)
            let mapped = SlotSessionMapper.sessionIDs(for: Set(list.map(\.worktree)), sessions: state.sessions, projects: state.projects)
            for index in list.indices { list[index].sessionID = mapped[list[index].worktree] }
            return list
        }
    }

    private func onTimelineIO<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            timelineIO.async { continuation.resume(returning: work()) }
        }
    }

    /// Live timeline watches (tests).
    var timelineFollowCount: Int { timelineFollows.count }
}
