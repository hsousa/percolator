import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A paired (or invited) remote device may tunnel the host's loopback: it already has full authority, and the request is
/// host-level, so it needs no `sub session:`.
@Suite(.timeLimit(.minutes(1))) struct RemotePortTests {
    @Test func aPairedRemoteDeviceMayOpenAndCloseAPortWithoutATopic() async throws {
        let dialer = FakePortDialer()
        dialer.serve(port: 5173)
        let f = try await RemoteFixture(portTunnel: PortTunnelConfiguration(dialer: dialer))
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        try await peer.hello()

        guard case .portOpened(let opened) = try await peer.request(.portOpen(PortOpenParams(port: 5173))) else {
            Issue.record("a paired device must be allowed port.open")
            await f.finish()
            return
        }
        #expect(PortWire.isPortStream(opened.streamID))
        #expect(try await peer.request(.portClose(PortCloseParams(streamID: opened.streamID))) == .accepted)
        // Handled by the server's own loop: the fixture's handler never saw either method.
        #expect(!(await f.handler.methods.contains("port.open")))
        await f.finish()
    }

    /// An invited device (Noise XXpsk0) is paired the same way once redeemed and has the same authority.
    @Test func anInvitedDeviceMayOpenAPortToo() async throws {
        let dialer = FakePortDialer()
        dialer.serve(port: 3000)
        let f = try await RemoteFixture(portTunnel: PortTunnelConfiguration(dialer: dialer))
        let (_, link) = try await f.invite()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let (peer, secure, _) = try await f.remoteClient(key: key, invitation: link.token)
        let hash = try #require(secure.handshakeHash)
        let proof = InvitationProof(id: InvitationProofs.id(token: link.token), proof: InvitationProofs.proof(token: link.token, handshakeHash: hash))
        try await peer.hello(invitation: proof)
        guard case .portOpened = try await peer.request(.portOpen(PortOpenParams(port: 3000))) else {
            Issue.record("an invited device must be allowed port.open")
            await f.finish()
            return
        }
        await f.finish()
    }

    /// A device that is still pending (unknown key) can do nothing but hello: port.open is `notPaired`.
    @Test func aPendingDeviceCannotOpenAPort() async throws {
        let dialer = FakePortDialer()
        dialer.serve(port: 3000)
        let f = try await RemoteFixture(portTunnel: PortTunnelConfiguration(dialer: dialer))
        let (peer, _, _) = try await f.remoteClient()
        _ = try await peer.send(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        _ = await peer.next()
        let answer = try await peer.request(.portOpen(PortOpenParams(port: 3000)))
        guard case .failure(let error) = answer else { Issue.record("expected notPaired"); await f.finish(); return }
        #expect(error.code == .notPaired)
        #expect(dialer.attempts.isEmpty)
        await f.finish()
    }
}
