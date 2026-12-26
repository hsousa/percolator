import Foundation
import PercolatorProtocol
import SlotsClient
import Synchronization

/// The live `slots.follow` streams, so shutdown can stop them and tests can count them.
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

/// `slots.follow` / `slots.timelines` (#706, ADR 0013) through `xcslot follow` / `timelines --json` (ADR 0030, #1059): the
/// daemon never opens a file under `live/`.
extension SlotMonitor {
    func followTimeline(_ jobID: String) async throws -> SlotTimelineFollow {
        guard let (pool, seq) = Self.parseJobID(jobID) else {
            throw ProtocolError(code: .invalidRequest, message: "Malformed job id \(jobID)")
        }
        // The CLI reads a leading `-` as an option; no such pool has a timeline.
        guard !pool.hasPrefix("-") else { throw ProtocolError(code: .notFound, message: "No timeline for job \(jobID)") }
        guard !shuttingDown else { throw ProtocolError(code: .internalError, message: "The daemon is stopping") }
        let environment = await environment()
        let stream = timelineStream, id = UUID(), follows = timelineFollows, job = "\(pool):\(seq)"
        let follow = try await SlotTimelineFollow.open(
            jobID: jobID, clock: clock, backoff: Self.respawnBackoff,
            start: { after in try stream.follow(jobID: job, after: after, environment: environment) },
            onStop: { follows.remove(id) },
            mergeQueue: { [weak self] meta in await self?.mergeQueueCheck(of: meta) }
        )
        if !follow.snapshot.ended { follows.add(id, follow) }
        // Stopped meanwhile (shutdown raced the start): end it now.
        if shuttingDown { follow.stop() }
        return follow
    }

    func timelines() async throws -> [SlotTimelineSummary] {
        guard let output = await control.run(.timelines, environment: await environment()) else {
            throw ProtocolError(code: .internalError, message: "Couldn't list timelines: xcslot couldn't be run")
        }
        guard case .value(let document) = SlotsQueueReply<SlotsTimelines>.decode(output, kind: SlotsTimelines.kind) else {
            throw ProtocolError(code: .internalError, message: "Couldn't list timelines: xcslot's answer was unreadable")
        }
        let state = await sessions.snapshot
        let root = mergeQueueRoot, landings = await landings()
        // Off `io`: the list never queues behind the queue's mapping.
        return await BlockingIO.runToCompletion {
            var list = document.timelines.map(SlotTimelineFollow.wire)
            let mapped = SlotSessionMapper.sessionIDs(for: Set(list.map(\.worktree)), sessions: state.sessions, projects: state.projects)
            for index in list.indices {
                let run = list[index]
                list[index].sessionID = mapped[run.worktree]
                guard let root, mapped[run.worktree] == nil else { continue }
                list[index].mergeQueue = SlotSessionMapper.mergeQueueCheck(
                    run.worktree, startedAt: run.startedAt, landings: landings, queues: state.mergeQueues, root: root)
            }
            return list
        }
    }

    private func mergeQueueCheck(of meta: SlotTimelineMeta) async -> SlotMergeQueueCheck? {
        guard let root = mergeQueueRoot else { return nil }
        let queues = await sessions.snapshot.mergeQueues, landings = await landings()
        return await BlockingIO.runToCompletion {
            SlotSessionMapper.mergeQueueCheck(meta.worktree, startedAt: meta.startedAt, landings: landings, queues: queues, root: root)
        }
    }

    /// Live timeline follows (tests).
    var timelineFollowCount: Int { timelineFollows.count }
}
