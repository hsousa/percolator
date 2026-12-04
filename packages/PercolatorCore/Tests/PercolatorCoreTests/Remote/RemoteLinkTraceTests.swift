import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1257: a remote link's trace names the paired device and why the daemon closed it.
@Suite(.timeLimit(.minutes(1))) struct RemoteLinkTraceTests {
    private func phone(_ f: RemoteFixture) async throws -> (Device, Peer) {
        let key = Curve25519.KeyAgreement.PrivateKey()
        let device = try await f.pair(key, name: "Hugo's Phone")
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello(kind: .ios)
        return (device, peer)
    }

    private func closedLine(_ f: RemoteFixture) async -> String? {
        #expect(await waitFor { f.links.all.contains { $0.contains("]: closed: ") } })
        return f.links.all.first { $0.contains("]: closed: ") }
    }

    @Test func anAdmittedLinkNamesItsDevice() async throws {
        let f = try await RemoteFixture()
        let (device, _) = try await phone(f)
        let peer = "[device \(device.id) \"Hugo's Phone\""
        #expect(f.links.all.contains { $0.hasSuffix("\(peer)]: admitted") })
        #expect(f.links.all.contains { $0.contains("\(peer) ios v\(ProtocolVersion.current)]: welcome seq ") })
        await f.finish()
    }

    @Test func aRevokedDeviceIsTheCloseReason() async throws {
        let f = try await RemoteFixture()
        let (device, peer) = try await phone(f)
        f.server.disconnect(deviceID: device.id)
        #expect(await peer.closes())
        #expect(await closedLine(f)?.hasSuffix("closed: device revoked") == true)
        await f.finish()
    }

    @Test func remoteAccessTurnedOffIsTheCloseReason() async throws {
        let f = try await RemoteFixture()
        let (_, peer) = try await phone(f)
        f.server.disconnectRemote()
        #expect(await peer.closes())
        #expect(await closedLine(f)?.hasSuffix("closed: remote access turned off") == true)
        await f.finish()
    }

    @Test func theBackgroundLimitIsTheCloseReason() async throws {
        let clock = ManualClock()
        let f = try await RemoteFixture(serverClock: clock)
        let (_, peer) = try await phone(f)
        let response = try await peer.request(.clientActivity(ClientActivityParams(state: .background)))
        #expect(response == .accepted)
        await clock.waitForSleepers()
        clock.advance(by: DaemonServer.backgroundLinkLimit)
        #expect(await peer.closes())
        #expect(await closedLine(f)?.hasSuffix("closed: background link limit reached") == true)
        await f.finish()
    }
}
