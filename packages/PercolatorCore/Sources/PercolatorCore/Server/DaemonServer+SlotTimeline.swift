import Foundation
import PercolatorProtocol
import Synchronization

/// `slots.follow` streams (#706): many per connection, one per job, host-level (no remote topic).
extension DaemonServer {
    /// Live follows a connection may hold at once (each holds a vnode watch: 4 fds).
    static let maxTimelineFollows = 16

    /// Set once a follow's stream is over (refused, ended, cancelled): it no longer counts toward the cap.
    final class TimelineFollowDone: Sendable {
        private let flag = Mutex(false)
        var isDone: Bool { flag.withLock { $0 } }
        func set() { flag.withLock { $0 = true } }
    }

    /// The connection's follows by job id, and the follow ids it handed out.
    struct TimelineStreams {
        var tasks: [String: (task: Task<Void, Never>, done: TimelineFollowDone)] = [:]
        private var lastFollowID: UInt64 = 0

        mutating func nextFollowID() -> UInt64 {
            lastFollowID += 1
            return lastFollowID
        }

        /// Follows still streaming (or about to).
        var liveCount: Int { tasks.values.count { !$0.done.isDone } }

        /// Drops entries whose stream is over (bounded: at most the live ones plus the one being added remain).
        mutating func pruneDone() { tasks = tasks.filter { !$0.value.done.isDone } }

        func cancelAll() {
            for entry in tasks.values { entry.task.cancel() }
        }
    }

    /// One `slots.follow`: waits for the follow of the same job it replaces, answers with the snapshot (stamped `followID`),
    /// then sends each delta until the run ends, the follow is cancelled (unfollow, replace, connection gone) or a send
    /// fails (which drops the connection). Refusals (`invalidRequest`, `notFound`) are the answer.
    static func followSlotTimeline(
        _ jobID: String, followID: UInt64, requestID: UInt64, replacing previous: Task<Void, Never>?, slots: any SlotSubscribing,
        on connection: any FrameTransport, done: TimelineFollowDone = TimelineFollowDone()
    ) async {
        defer { done.set() }
        await previous?.value
        let superseded = ProtocolError(code: .internalError, message: "This timeline follow was replaced or unfollowed")
        guard !Task.isCancelled else {
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        let follow: SlotTimelineFollow
        do {
            follow = try await slots.followTimeline(jobID)
        } catch {
            let refusal = error as? ProtocolError ?? ProtocolError(code: .internalError, message: "Couldn't read the timeline: \(error)")
            _ = try? await send(.failure(refusal), id: requestID, on: connection)
            return
        }
        defer { follow.stop() }
        guard !Task.isCancelled else {
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        let limit = connection.maxPayloadLength
        do {
            var snapshot = follow.snapshot
            snapshot.followID = followID
            try await connection.send(fittedTimeline(snapshot, limit: limit) { .response(id: requestID, .slotTimeline($0)) })
            while let next = await follow.next() {
                var delta = next
                delta.followID = followID
                try await connection.send(fittedTimeline(delta, limit: limit, as: Envelope.slotTimeline))
            }
        } catch {
            if !Task.isCancelled { connection.cancel() }
        }
    }

    /// `snapshot` as a frame within `limit`: the oldest samples dropped first, then events, then lines (`trimmed`).
    static func fittedTimeline(
        _ snapshot: SlotTimelineSnapshot, limit: Int, as envelope: (SlotTimelineSnapshot) -> Envelope
    ) throws -> Frame {
        try trimmed(snapshot, limit: limit, envelope: envelope, cuts: [
            (snapshot.samples.count, { value, kept in value.samples = Array(value.samples.suffix(kept)); value.trimmed = true }),
            (snapshot.events.count, { value, kept in value.events = Array(value.events.suffix(kept)); value.trimmed = true }),
            (snapshot.lines.count, { value, kept in value.lines = Array(value.lines.suffix(kept)); value.trimmed = true }),
        ])
    }

    /// `delta` as a frame within `limit`: the oldest lines dropped first (`skipped`), then samples, then events.
    static func fittedTimeline(_ delta: SlotTimelineDelta, limit: Int, as envelope: (SlotTimelineDelta) -> Envelope) throws -> Frame {
        try trimmed(delta, limit: limit, envelope: envelope, cuts: [
            (delta.lines.count, { value, kept in value.lines = Array(value.lines.suffix(kept)); value.skipped = true }),
            (delta.samples.count, { value, kept in value.samples = Array(value.samples.suffix(kept)) }),
            (delta.events.count, { value, kept in value.events = Array(value.events.suffix(kept)) }),
        ])
    }

    /// The first cut that makes `value` fit keeps the most of its list (binary search); earlier cuts empty theirs.
    private static func trimmed<Value>(
        _ value: Value, limit: Int, envelope: (Value) -> Envelope, cuts: [(count: Int, keep: (inout Value, Int) -> Void)]
    ) throws -> Frame {
        func fitting(_ candidate: Value) throws -> Frame? {
            let frame = try envelope(candidate).frame()
            return FrameCodec.fits(frame) && frame.payload.count <= limit ? frame : nil
        }
        if let whole = try fitting(value) { return whole }
        var current = value
        for cut in cuts {
            let base = current
            let best = try largestFitting(below: cut.count) { kept in
                var candidate = base
                cut.keep(&candidate, kept)
                return try fitting(candidate)
            }
            if let best { return best }
            cut.keep(&current, 0)
        }
        return try envelope(current).frame()
    }
}
