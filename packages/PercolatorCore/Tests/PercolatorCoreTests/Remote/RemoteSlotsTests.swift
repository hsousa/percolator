import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore
import Slots
import SlotsClient

/// A fixed queue that counts subscribes.
actor FixedSlots: SlotSubscribing {
    static let snapshot = SlotSnapshot(revision: 4, pools: [SlotPool(name: "xcode", budget: 2, used: 0)], jobs: [])
    private(set) var subscribes = 0

    func subscribe() async -> (snapshot: SlotSnapshot, events: AsyncStream<SlotSnapshot>) {
        subscribes += 1
        return (Self.snapshot, AsyncStream { _ in })
    }

    func prioritize(_ params: SlotPrioritizeParams) async throws {}
    func cancel(_ params: SlotCancelParams) async throws {}

    static let timeline = SlotTimelineSnapshot(jobID: "xcode:1", followID: 0, meta: nil, events: [], samples: [], lines: ["done"], ended: true, exit: 0)
    private(set) var follows: [String] = []

    /// A finished timeline: the snapshot, then nothing.
    func followTimeline(_ jobID: String) async throws -> SlotTimelineFollow {
        follows.append(jobID)
        let line = try SlotsAPI.line(SlotsTimelineSnapshot(
            jobID: "xcode:1", meta: nil, events: [], samples: [], lines: ["done"], ended: true, exit: 0, cursor: "1.0.0.0.5"))
        return try await SlotTimelineFollow.open(
            jobID: jobID, clock: ContinuousClock(), backoff: [.zero],
            start: { _ in SlotWatchChild(lines: AsyncStream { $0.yield(line); $0.finish() }, stop: {}, ended: { "exited" }) },
            onStop: {}
        )
    }

    func timelines() async throws -> [SlotTimelineSummary] { [] }
    func shutdown() async {}
}

/// The queue is machine-wide (#192): a paired remote device may follow it without joining any session topic, and may
/// prioritize and cancel jobs (same trust as interrupting an agent).
@Suite(.timeLimit(.minutes(1))) struct RemoteSlotsTests {
    @Test func aPairedRemoteDeviceMayUseEverySlotsRequestWithoutATopic() async throws {
        let slots = FixedSlots()
        let f = try await RemoteFixture(slots: slots)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()

        #expect(try await peer.request(.slotsSubscribe) == .slotSnapshot(FixedSlots.snapshot))
        #expect(await slots.subscribes == 1)
        #expect(try await peer.request(.slotsUnsubscribe) == .accepted)
        // A job's timeline (#706): host-level too, no `sub`.
        var timeline = FixedSlots.timeline
        timeline.followID = 1
        #expect(try await peer.request(.slotsFollow(SlotFollowParams(jobID: "xcode:1"))) == .slotTimeline(timeline))
        #expect(await slots.follows == ["xcode:1"])
        #expect(try await peer.request(.slotsUnfollow(SlotFollowParams(jobID: "xcode:1"))) == .accepted)
        let session = SessionID(host: HostID(rawValue: "t"), local: "s")
        // The fixture's handler records the method and answers `.accepted`; the remote gate would answer `invalidRequest`.
        let oneShots = [Request.slotsPrioritize(SlotPrioritizeParams(sessionID: session)), .slotsCancel(SlotCancelParams(jobID: "xcode:1")), .slotsTimelines]
        for request in oneShots {
            #expect(try await peer.request(request) == .accepted)
            #expect(await f.handler.methods.contains(request.method))
        }
        await f.finish()
    }

    @Test func aDaemonWithoutSlotsRefusesAFollow() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        guard case let .failure(error) = try await peer.request(.slotsFollow(SlotFollowParams(jobID: "xcode:1"))) else {
            Issue.record("expected a refusal"); return
        }
        #expect(error.code == .invalidRequest)
        await f.finish()
    }
}
