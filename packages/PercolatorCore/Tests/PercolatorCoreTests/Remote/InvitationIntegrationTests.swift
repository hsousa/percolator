import CryptoKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

// Issue #169 end to end: an invitation created over the local socket, redeemed over a real loopback `WebSocketListener`
// + `SecureTransport` (the invited handshake keyed by the link's token, #176). The gate's own cases (expiry, busy slot, known keys) are in `InvitationGateTests`.

private struct Home {
    let temp: TempDir
    let paths: PercolatorPaths

    init(remoteConfig: String = #"{"enabled": true, "bind": ["127.0.0.1"]}"#) throws {
        temp = try TempDir()
        paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        try Data(#"{"remote": \#(remoteConfig)}"#.utf8).write(to: paths.configFile)
    }

    func daemon() async throws -> Daemon {
        try await Daemon(
            paths: paths, version: "test", environment: { [:] }, terminalShell: nil, registry: ProcessGroupRegistry(), remoteAnyPort: true
        )
    }

    func local() async throws -> DaemonClient {
        try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test).client
    }
}

/// Dials the host: the invited handshake keyed by `token`, else plain XX.
private func secureDial(port: UInt16, key: Curve25519.KeyAgreement.PrivateKey, token: Data? = nil) async throws -> SecureTransport {
    let ws = try await WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!)
    let secure = SecureTransport(base: ws, role: .initiator, staticKey: key, invitation: token.flatMap { InvitedHandshake.Token($0) })
    try await secure.start()
    return secure
}

private func proof(_ token: Data, hash: Data) -> InvitationProof {
    InvitationProof(id: InvitationProofs.id(token: token), proof: InvitationProofs.proof(token: token, handshakeHash: hash))
}

private func code(_ response: Response) -> ProtocolError.Code? {
    guard case .failure(let error) = response else { return nil }
    return error.code
}

private func invite(_ local: DaemonClient) async throws -> (Invitation, PairingLink) {
    guard case .invitation(let invitation) = try await local.request(.invitationCreate) else { throw PeerError.unexpected("no invitation") }
    return (invitation, try PairingLink.parse(invitation.link))
}

/// Dials the host as a joiner (the invited handshake); checks the host key against the link before sending anything.
private func join(port: UInt16, link: PairingLink, key: Curve25519.KeyAgreement.PrivateKey = .init()) async throws -> (Peer, InvitationProof) {
    let secure = try await secureDial(port: port, key: key, token: link.token)
    #expect(secure.peerStaticKey?.rawRepresentation == link.hostKey)
    return (Peer(secure), proof(link.token, hash: try #require(secure.handshakeHash)))
}

/// How an invited handshake keyed by `token` fails (nil when it completes).
private func refusal(port: UInt16, token: Data) async -> SecureTransportError? {
    do {
        let secure = try await secureDial(port: port, key: .init(), token: token)
        secure.cancel()
        return nil
    } catch {
        return error as? SecureTransportError
    }
}

private func hello(_ peer: Peer, invitation: InvitationProof?) async throws -> Response {
    try await peer.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios, deviceName: "Phone", invitation: invitation)))
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct InvitationIntegrationTests {
    @Test func inviteJoinWelcomeThenReuseFails() async throws {
        let home = try Home()
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        let port = try #require(await daemon.remoteBoundPorts.first)
        let local = try await home.local()

        let (invitation, link) = try await invite(local)
        #expect(link.urls.first == "ws://127.0.0.1:\(port)")
        let hostKey = try HostKeyStore.loadOrCreate(at: home.paths.hostKeyFile)
        #expect(link.hostKey == hostKey.publicKey.rawRepresentation)
        guard case .remoteStatus(let open) = try await local.request(.remoteStatus) else { Issue.record("expected status"); return }
        #expect(open.invitation?.id == invitation.id)

        let key = Curve25519.KeyAgreement.PrivateKey()
        let (peer, firstProof) = try await join(port: port, link: link, key: key)
        guard case .welcome = try await hello(peer, invitation: firstProof) else { Issue.record("expected a welcome"); return }

        guard case .devices(let devices) = try await local.request(.deviceList) else { Issue.record("expected devices"); return }
        #expect(devices.count == 1)
        #expect(devices.first?.publicKey == key.publicKey.rawRepresentation.base64EncodedString())
        #expect(await pollUntil { await daemon.remoteStatus.invitation == nil })
        guard case .remoteStatus(let after) = try await local.request(.remoteStatus) else { Issue.record("expected status"); return }
        #expect(after.invitation == nil)

        // The same link again, from another device: refused as used in the handshake, before any hello.
        #expect(await refusal(port: port, token: link.token) == .invitationRefused(.used))
        guard case .devices(let still) = try await local.request(.deviceList) else { Issue.record("expected devices"); return }
        #expect(still.count == 1)
        await local.close()
        await daemon.stop()
    }

    @Test func aProofFromAnotherHandshakeIsInvalid() async throws {
        let home = try Home()
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        let port = try #require(await daemon.remoteBoundPorts.first)
        let local = try await home.local()
        let (_, link) = try await invite(local)

        // A relay replaying a proof it saw on another connection.
        let (other, _) = try await join(port: port, link: link)
        let otherHash = try #require((other.transport as? SecureTransport)?.handshakeHash)
        let (peer, _) = try await join(port: port, link: link)
        #expect(code(try await hello(peer, invitation: proof(link.token, hash: otherHash))) == .invitationInvalid)
        #expect(await peer.closes())
        other.transport.cancel()
        guard case .devices(let devices) = try await local.request(.deviceList) else { Issue.record("expected devices"); return }
        #expect(devices.isEmpty)
        await local.close()
        await daemon.stop()
    }

    @Test func aWrongTokenIsRefusedInTheHandshakeAndTheLinkStillWorks() async throws {
        let home = try Home()
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        let port = try #require(await daemon.remoteBoundPorts.first)
        let local = try await home.local()
        let (invitation, link) = try await invite(local)

        #expect(await refusal(port: port, token: Data(repeating: 5, count: 16)) == .invitationRefused(.invalid))
        // A plain handshake carrying the link's valid proof never redeems it.
        let plain = try await secureDial(port: port, key: .init())
        let plainProof = proof(link.token, hash: try #require(plain.handshakeHash))
        let plainPeer = Peer(plain)
        #expect(code(try await hello(plainPeer, invitation: plainProof)) == .invitationInvalid)
        #expect(await plainPeer.closes())
        #expect(await daemon.remoteStatus.invitation?.id == invitation.id)

        let (peer, joinProof) = try await join(port: port, link: link)
        guard case .welcome = try await hello(peer, invitation: joinProof) else { Issue.record("expected a welcome"); return }
        guard case .devices(let devices) = try await local.request(.deviceList) else { Issue.record("expected devices"); return }
        #expect(devices.count == 1)
        peer.transport.cancel()
        await local.close()
        await daemon.stop()
    }

    @Test func aPairedRemoteDeviceCanCreateInvitations() async throws {
        let home = try Home()
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        let port = try #require(await daemon.remoteBoundPorts.first)
        let local = try await home.local()
        let (_, link) = try await invite(local)

        let (peer, joinProof) = try await join(port: port, link: link)
        guard case .welcome = try await hello(peer, invitation: joinProof) else { Issue.record("expected a welcome"); return }
        let response = try await peer.request(.invitationCreate)
        guard case .invitation(let created) = response else { Issue.record("expected an invitation, got \(response)"); return }
        #expect(await daemon.remoteStatus.invitation == created)
        peer.transport.cancel()
        await local.close()
        await daemon.stop()
    }

    @Test func invitationOnlyRefusesUninvitedDevicesButPairsInvitedOnes() async throws {
        let home = try Home(remoteConfig: #"{"enabled": true, "bind": ["127.0.0.1"], "invitationOnly": true}"#)
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        let port = try #require(await daemon.remoteBoundPorts.first)
        let local = try await home.local()
        let (_, link) = try await invite(local)

        let uninvited = Peer(try await secureDial(port: port, key: .init()))
        #expect(code(try await hello(uninvited, invitation: nil)) == .notPaired)
        #expect(await uninvited.closes())

        let (peer, joinProof) = try await join(port: port, link: link)
        guard case .welcome = try await hello(peer, invitation: joinProof) else { Issue.record("expected a welcome"); return }
        guard case .devices(let devices) = try await local.request(.deviceList) else { Issue.record("expected devices"); return }
        #expect(devices.count == 1)
        peer.transport.cancel()
        await local.close()
        await daemon.stop()
    }
}
