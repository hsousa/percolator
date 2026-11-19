import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A paired remote device may read and reclaim a project's disk (#804, ADR 0017): `disk.*` are ordinary project methods,
/// host-level (no session topic), so a remote host's Disk section works from the Mac app.
@Suite(.timeLimit(.minutes(1))) struct RemoteDiskTests {
    @Test func aPairedRemoteDeviceMaySendDiskUsageAndReclaim() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        let project = ProjectID(host: HostID(rawValue: "t"), local: "p")
        // The fixture's handler records the method and answers `.accepted`; the remote gate would answer an error.
        #expect(try await peer.request(.diskUsage(DiskUsageParams(projectID: project))) == .accepted)
        #expect(try await peer.request(.diskReclaim(DiskReclaimParams(projectID: project, dryRun: true))) == .accepted)
        #expect(await f.handler.methods.contains("disk.usage"))
        #expect(await f.handler.methods.contains("disk.reclaim"))
        await f.finish()
    }
}
