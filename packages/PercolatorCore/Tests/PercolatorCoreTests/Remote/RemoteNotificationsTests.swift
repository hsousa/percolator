import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `notifications.subscribe` from a remote device (#177): host-level (no `sub session:` needed), and gone with the
/// connection when the device is revoked.
@Suite(.serialized, .timeLimit(.minutes(1))) struct RemoteNotificationsTests {
    static let session = SessionID(host: HostID(rawValue: "t"), local: "a")

    @Test func aRemoteSubscribesWithoutAnyTopicAndRevokeDropsIt() async throws {
        let held = HeldNotifications()
        let f = try await RemoteFixture(notifications: held)
        let key = Curve25519.KeyAgreement.PrivateKey()
        let device = try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()

        let params = NotificationsSubscribeParams(kinds: NotificationKind.allCases)
        #expect(try await peer.request(.notificationsSubscribe(params)) == .accepted)
        await held.push(HostNotification(id: "n1", sessionID: Self.session, kind: .finished))
        guard case .notification(let pushed)? = await peer.next() else { Issue.record("expected a notification"); return }
        #expect(pushed.id == "n1")
        // A terminal's notification (#194) reaches the device with its terminal and text.
        let terminal = TerminalID(host: HostID(rawValue: "t"), local: "term")
        let alert = HostNotification(id: "n2", sessionID: Self.session, kind: .terminal, terminalID: terminal, title: "Build", body: "done")
        await held.push(alert)
        guard case .notification(let pushedAlert)? = await peer.next() else { Issue.record("expected a terminal notification"); return }
        #expect(pushedAlert == alert)

        #expect(await f.remote.handle(.deviceRevoke(id: device.id)) == .accepted)
        #expect(await peer.closes())
        #expect(await pollUntil { await held.allReleased })
        #expect(await held.live == 0)
        await f.finish()
    }
}
