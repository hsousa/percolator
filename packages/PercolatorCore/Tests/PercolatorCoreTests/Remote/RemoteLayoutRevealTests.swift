import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `layout.revealed` (#67) reaches every connection that gets the session's `session.upserted`: local and remote alike,
/// after the un-collapse it caused.
@Suite(.serialized, .timeLimit(.minutes(1))) struct RemoteLayoutRevealTests {
    @Test func localAndRemoteConnectionsGetTheUncollapseThenTheReveal() async throws {
        let f = try await RemoteFixture()
        let (session, tab) = try await RemoteBrowserContextTests().seeded(f)
        try await f.store.applyLayout([.setCollapsed(.side, true)], to: session.id)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        let local = RemoteBrowserContextTests().localPeer(f)
        try await local.hello()
        let updated = try await f.store.revealTab(.browser(tab), in: session.id)
        #expect(updated.effectiveLayout.sideCollapsed == false)
        let reveal = Event.layoutRevealed(LayoutRevealParams(sessionID: session.id, surface: .browser(tab)))
        for peer in [remote, local] {
            guard case .sessionUpserted(let upserted) = try await peer.event(includingDevices: false) else {
                Issue.record("expected session.upserted first"); continue
            }
            #expect(upserted.effectiveLayout.sideCollapsed == false)
            #expect(try await peer.event(includingDevices: false) == reveal)
        }
        await f.finish()
    }
}
