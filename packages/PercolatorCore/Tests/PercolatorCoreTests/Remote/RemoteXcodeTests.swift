import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A paired remote device picks a remote host's Xcode (#1066): `xcode.list` and the setters are ordinary host methods, so
/// the host answers with its own Xcodes and stores its own choices.
@Suite(.timeLimit(.minutes(1))) struct RemoteXcodeTests {
    @Test func aPairedRemoteDeviceMayListXcodesAndSetChoices() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        let host = HostID(rawValue: "t")
        // The fixture's handler records the method and answers `.accepted`; the remote gate would answer an error.
        #expect(try await peer.request(.xcodeList) == .accepted)
        #expect(try await peer.request(.projectSetXcode(ProjectXcodeParams(projectID: ProjectID(host: host, local: "p"), xcode: "27"))) == .accepted)
        #expect(try await peer.request(.sessionSetXcode(SessionXcodeParams(sessionID: SessionID(host: host, local: "s"), xcode: nil))) == .accepted)
        #expect(await f.handler.methods.contains("xcode.list"))
        #expect(await f.handler.methods.contains("project.setXcode"))
        #expect(await f.handler.methods.contains("session.setXcode"))
        await f.finish()
    }

    /// The UI-tests screen choice and the user shims are host methods too (#1011).
    @Test func aPairedRemoteDeviceMayChooseTheScreenAndInstallTheUserShims() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        let host = HostID(rawValue: "t")
        #expect(try await peer.request(.projectSetUITestsScreen(ProjectUITestsScreenParams(projectID: ProjectID(host: host, local: "p"), allowed: true))) == .accepted)
        #expect(try await peer.request(.hostSetUserShims(HostUserShimsParams(installed: true))) == .accepted)
        #expect(await f.handler.methods.contains("project.setUITestsScreen"))
        #expect(await f.handler.methods.contains("host.setUserShims"))
        await f.finish()
    }
}
