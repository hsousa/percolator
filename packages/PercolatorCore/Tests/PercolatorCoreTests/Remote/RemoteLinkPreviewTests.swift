import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A paired remote device may ask for link previews (#228): the host answers with its own accounts, so `link.preview` is
/// never local-only.
@Suite(.timeLimit(.minutes(1))) struct RemoteLinkPreviewTests {
    @Test func aPairedRemoteDeviceGetsALinkPreview() async throws {
        let m = try await ManagerFixture.make()
        defer { m.temp.remove() }
        let provider = ScriptedProvider(.preview("Remote card"))
        let handler = RequestHandler(
            manager: m.manager, store: m.store, agents: m.agents, terminals: m.terminals, hostID: ManagerFixture.host,
            gate: .test, linkPreviews: LinkPreviewService(providers: [provider])
        )
        let f = try await RemoteFixture(gate: .test, serverHandler: handler)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()
        let response = try await peer.request(.linkPreview(LinkPreviewParams(url: "https://example.com/page")))
        guard case .linkPreview(let preview) = response else {
            Issue.record("expected linkPreview, got \(response)")
            await f.finish()
            return
        }
        #expect(preview.title == "Remote card")
        #expect(provider.calls == ["https://example.com/page"])
        await f.finish()
    }
}
