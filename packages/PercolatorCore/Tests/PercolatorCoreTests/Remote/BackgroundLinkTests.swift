import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A phone's link kept open while the app is in the background (#1196): a `background` report takes it out of the
/// foreground set (pushes go out), its silence is tolerated, and the daemon closes it once it stayed backgrounded for
/// `DaemonServer.backgroundLinkLimit`; any other report undoes all of it.
@Suite(.timeLimit(.minutes(1))) struct BackgroundLinkTests {
    private struct Phone {
        let device: Device
        let peer: Peer
        /// The server's end under the Noise layer: what the server's liveness settings reach.
        let served: LoopbackTransport
    }

    private func phone(_ f: RemoteFixture) async throws -> Phone {
        let key = Curve25519.KeyAgreement.PrivateKey()
        let device = try await f.pair(key)
        let (peer, _, served) = try await f.remoteClient(key: key)
        try await peer.hello(kind: .ios)
        return Phone(device: device, peer: peer, served: served)
    }

    private func report(_ state: ClientActivityState, _ phone: Phone) async throws {
        let response = try await phone.peer.request(.clientActivity(ClientActivityParams(state: state)))
        #expect(response == .accepted)
    }

    /// True once the connection closed (whatever events came first).
    private func closes(_ peer: Peer) async -> Bool {
        while await peer.next() != nil {}
        return true
    }

    @Test func theLimitIsTenMinutes() {
        #expect(DaemonServer.backgroundLinkLimit == .seconds(10 * 60))
    }

    @Test func aBackgroundedPhoneIsNotInTheForegroundUntilItIsActiveAgain() async throws {
        let f = try await RemoteFixture()
        let phone = try await phone(f)
        #expect(f.server.foregroundDeviceIDs() == [phone.device.id])

        try await report(.background, phone)
        #expect(f.server.foregroundDeviceIDs().isEmpty, "pushes must go to a backgrounded phone")
        #expect(f.remote.foregroundDeviceIDs().isEmpty, "the push path reads the same set")
        #expect(f.server.connectedDeviceIDs() == [phone.device.id], "still listed as connected")
        #expect(f.remote.connectedDeviceIDs() == [phone.device.id])

        try await report(.active, phone)
        #expect(f.server.foregroundDeviceIDs() == [phone.device.id])
        await f.finish()
    }

    @Test func aBackgroundedPhonesSilenceIsTolerated() async throws {
        let f = try await RemoteFixture()
        let phone = try await phone(f)
        #expect(!phone.served.toleratesSilence)

        try await report(.background, phone)
        #expect(phone.served.toleratesSilence)

        try await report(.active, phone)
        #expect(!phone.served.toleratesSilence)
        await f.finish()
    }

    @Test func aLinkBackgroundedPastTheLimitIsClosed() async throws {
        let clock = ManualClock()
        let f = try await RemoteFixture(serverClock: clock)
        let phone = try await phone(f)
        try await report(.background, phone)
        await clock.waitForSleepers()
        clock.advance(by: DaemonServer.backgroundLinkLimit - .seconds(1))
        #expect(f.server.foregroundDeviceIDs().isEmpty)
        #expect(phone.served.cancelCount == 0, "closed before the limit")
        clock.advance(by: .seconds(1))
        #expect(await closes(phone.peer))
        await f.finish()
    }

    @Test func comingBackBeforeTheLimitKeepsTheLink() async throws {
        let clock = ManualClock()
        let f = try await RemoteFixture(serverClock: clock)
        let phone = try await phone(f)
        try await report(.background, phone)
        await clock.waitForSleepers()
        try await report(.active, phone)
        clock.advance(by: DaemonServer.backgroundLinkLimit * 2)
        // Still served: a request is answered.
        try await report(.active, phone)
        #expect(f.server.foregroundDeviceIDs() == [phone.device.id])
        await f.finish()
    }

    /// Each `background` report starts the limit over (a second background trip after a return).
    @Test func aSecondBackgroundTripStartsTheLimitOver() async throws {
        let clock = ManualClock()
        let f = try await RemoteFixture(serverClock: clock)
        let phone = try await phone(f)
        try await report(.background, phone)
        await clock.waitForSleepers()
        clock.advance(by: .seconds(8 * 60))
        try await report(.active, phone)
        try await report(.background, phone)
        await clock.waitForSleepers()
        clock.advance(by: .seconds(8 * 60))
        try await report(.active, phone)
        #expect(f.server.foregroundDeviceIDs() == [phone.device.id])
        await f.finish()
    }
}
