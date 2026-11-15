import Foundation
import PercolatorProtocol

/// A job's xcslot timeline over `slots.follow` and the retained-runs list (#706, ADR 0013).
extension DaemonClient {
    /// One `slots.follow` stream. Deltas that arrive before the answer is known are held; once it is, only the ones
    /// carrying its `followID` are kept (the rest belong to a follow this one replaced).
    struct SlotTimelineSubscription {
        let continuation: AsyncStream<SlotTimelineDelta>.Continuation
        var followID: UInt64?
        var held: [SlotTimelineDelta] = []
    }

    /// Deltas buffered per stream (and held per pending follow); past it the stream ends so its consumer re-follows from a
    /// fresh snapshot rather than miss records.
    static let slotTimelineCapacity = 512

    /// Follows job `job`'s timeline (`<pool>:<seq>`): the snapshot so far, then its deltas in order. One stream per job: a
    /// new follow of the same job replaces (and ends) the previous one. Ends on `unfollowSlotTimeline(job:)`, when the
    /// consumer falls `slotTimelineCapacity` deltas behind, or when the connection closes. `notFound`: no timeline.
    public func followSlotTimeline(job: String) async throws -> (snapshot: SlotTimelineSnapshot, events: AsyncStream<SlotTimelineDelta>) {
        if isClosed { throw ClientError.connectionClosed }
        let (stream, continuation) = AsyncStream.makeStream(
            of: SlotTimelineDelta.self, bufferingPolicy: .bufferingOldest(Self.slotTimelineCapacity)
        )
        slotTimelineStreams[job]?.continuation.finish()
        slotTimelineStreams[job] = SlotTimelineSubscription(continuation: continuation)
        let response: Response
        do {
            response = try await request(.slotsFollow(SlotFollowParams(jobID: job)))
        } catch {
            dropSlotTimeline(job, continuation)
            throw error
        }
        switch response {
        case .slotTimeline(let snapshot):
            guard var current = slotTimelineStreams[job], current.continuation == continuation else {
                continuation.finish() // replaced or ended while the response was in flight
                return (snapshot, stream)
            }
            current.followID = snapshot.followID
            let held = current.held.filter { $0.followID == snapshot.followID }
            current.held = []
            slotTimelineStreams[job] = current
            for delta in held { deliverSlotTimeline(delta) }
            return (snapshot, stream)
        case .failure(let error):
            dropSlotTimeline(job, continuation)
            throw error
        default:
            dropSlotTimeline(job, continuation)
            throw ClientError.unexpectedResponse
        }
    }

    public func unfollowSlotTimeline(job: String) async throws {
        slotTimelineStreams.removeValue(forKey: job)?.continuation.finish()
        try await expectAccepted(.slotsUnfollow(SlotFollowParams(jobID: job)))
    }

    /// The retained timelines, newest first.
    public func slotTimelines() async throws -> [SlotTimelineSummary] {
        switch try await request(.slotsTimelines) {
        case .slotTimelines(let list): return list
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    func dropSlotTimeline(_ job: String, _ continuation: AsyncStream<SlotTimelineDelta>.Continuation) {
        continuation.finish()
        if let current = slotTimelineStreams[job], current.continuation == continuation { slotTimelineStreams[job] = nil }
    }

    func deliverSlotTimeline(_ delta: SlotTimelineDelta) {
        guard var subscription = slotTimelineStreams[delta.jobID] else { return }
        guard let followID = subscription.followID else {
            subscription.held.append(delta)
            slotTimelineStreams[delta.jobID] = subscription
            if subscription.held.count > Self.slotTimelineCapacity { dropSlotTimeline(delta.jobID, subscription.continuation) }
            return
        }
        guard delta.followID == followID else { return }
        if case .dropped = subscription.continuation.yield(delta) {
            dropSlotTimeline(delta.jobID, subscription.continuation)
        }
    }

    func finishSlotTimelineStreams() {
        let streams = slotTimelineStreams.values
        slotTimelineStreams.removeAll()
        for subscription in streams { subscription.continuation.finish() }
    }
}
