import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A paired remote device has the local authority except pairing, invitations and remote access: `agent.clear` is allowed (#122).
@Suite(.timeLimit(.minutes(1))) struct RemoteClearTests {
    @Test func aPairedRemoteDeviceMaySendAgentClear() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        let agent = AgentID(host: HostID(rawValue: "t"), local: "a1")
        // The fixture's handler records the method and answers `.accepted`; the remote gate would answer `invalidRequest`.
        #expect(try await peer.request(.agentClear(AgentTarget(agentID: agent))) == .accepted)
        #expect(await f.handler.methods.contains("agent.clear"))
        await f.finish()
    }
}
