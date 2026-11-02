import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A paired remote device may remove a project (#242): `project.remove` is not in the remote gate's restricted list.
@Suite(.timeLimit(.minutes(1))) struct RemoteProjectRemoveTests {
    @Test func aPairedRemoteDeviceMaySendProjectRemove() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        let params = ProjectRemoveParams(projectID: ProjectID(host: HostID(rawValue: "t"), local: "p"), removeWorktrees: true, force: true)
        // The fixture's handler records the method and answers `.accepted`; the remote gate would answer `invalidRequest`.
        #expect(try await peer.request(.projectRemove(params)) == .accepted)
        #expect(await f.handler.methods.contains("project.remove"))
        await f.finish()
    }
}
