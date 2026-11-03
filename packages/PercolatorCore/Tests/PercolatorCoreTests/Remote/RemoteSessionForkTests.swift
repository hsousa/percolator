import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A paired remote device may fork a session (#147): `session.fork` is not in the remote gate's restricted list.
@Suite(.timeLimit(.minutes(1))) struct RemoteSessionForkTests {
    @Test func aPairedRemoteDeviceMaySendSessionFork() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        let host = HostID(rawValue: "t")
        let params = SessionForkParams(
            sessionID: SessionID(host: host, local: "s"), agentID: AgentID(host: host, local: "a"), messageID: "msg_1", workspace: .same, name: "n"
        )
        // The fixture's handler records the method and answers `.accepted`; the remote gate would answer `invalidRequest`.
        #expect(try await peer.request(.sessionFork(params)) == .accepted)
        #expect(await f.handler.methods.contains("session.fork"))
        await f.finish()
    }
}
