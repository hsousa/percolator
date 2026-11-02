import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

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
        let session = SessionID(host: HostID(rawValue: "t"), local: "s")
        // The fixture's handler records the method and answers `.accepted`; the remote gate would answer `invalidRequest`.
        for request in [Request.slotsPrioritize(SlotPrioritizeParams(sessionID: session)), .slotsCancel(SlotCancelParams(jobID: "xcode:1"))] {
            #expect(try await peer.request(request) == .accepted)
            #expect(await f.handler.methods.contains(request.method))
        }
        await f.finish()
    }
}
