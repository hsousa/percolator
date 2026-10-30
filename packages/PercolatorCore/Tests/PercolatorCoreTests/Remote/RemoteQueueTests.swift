import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A paired remote device may use the prompt queue's requests (#148): `agent.queueSendNow`, `agent.queueCancel` and
/// `agent.queueTake` are never local-only.
@Suite(.timeLimit(.minutes(1))) struct RemoteQueueTests {
    @Test func aPairedRemoteDeviceMaySendTheQueueRequests() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        let target = QueuedPromptTarget(agentID: AgentID(host: HostID(rawValue: "t"), local: "a1"), id: "q1")
        // The fixture's handler records the method and answers `.accepted`; the remote gate would answer `invalidRequest`.
        for request in [Request.agentQueueSendNow(target), .agentQueueCancel(target), .agentQueueTake(target)] {
            #expect(try await peer.request(request) == .accepted)
            #expect(await f.handler.methods.contains(request.method))
        }
        await f.finish()
    }
}
