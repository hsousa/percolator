import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The remote gate redeeming a pairing invitation (`DaemonServer.pendingPairing`) and `remote.invitationOnly`, over real
/// Noise on loopback: an invited join runs the invited (PSK) handshake (#176), which the open invitation keys and refuses.
@Suite(.timeLimit(.minutes(1))) struct InvitationGateTests {
    private let project = Project(id: ProjectID(host: HostID(rawValue: "t"), local: "p"), name: "p", path: "/p", isGitRepository: false)

    /// The proof a joiner holding `token` computes on a connection whose handshake hash is `hash`.
    private func proof(_ token: Data, hash: Data) -> InvitationProof {
        InvitationProof(id: InvitationProofs.id(token: token), proof: InvitationProofs.proof(token: token, handshakeHash: hash))
    }

    /// A remote client that completed the invited handshake with `link`'s token (unless `plain`), with the proof for
    /// `link` on its own handshake hash (nothing sent).
    private func joiner(
        _ f: RemoteFixture, _ link: PairingLink, key: Curve25519.KeyAgreement.PrivateKey = .init(), source: String = "10.0.0.1",
        plain: Bool = false
    ) async throws -> (Peer, SecureTransport, InvitationProof) {
        let (peer, secure, _) = try await f.remoteClient(key: key, source: source, invitation: plain ? nil : link.token)
        let hash = try #require(secure.handshakeHash)
        return (peer, secure, proof(link.token, hash: hash))
    }

    /// How an invited handshake keyed by `token` fails (nil if it completed: the test fails then).
    private func refusal(_ f: RemoteFixture, token: Data, source: String = "10.0.0.1") async -> SecureTransportError? {
        do {
            let (_, secure, _) = try await f.remoteClient(source: source, invitation: token)
            secure.cancel()
            Issue.record("the invited handshake completed")
            return nil
        } catch {
            return error as? SecureTransportError
        }
    }

    /// The response to a hello carrying `invitation`.
    private func hello(_ peer: Peer, name: String? = "Phone", version: Int = ProtocolVersion.current, invitation: InvitationProof?)
        async throws -> Response {
        try await peer.request(.hello(Hello(
            protocolVersion: version, clientKind: .ios, transport: "remote", deviceName: name, invitation: invitation
        )))
    }

    private func code(_ response: Response) -> ProtocolError.Code? {
        guard case .failure(let error) = response else { return nil }
        return error.code
    }

    /// Joins with `link` as a new device and returns it.
    @discardableResult
    private func join(_ f: RemoteFixture, _ link: PairingLink, key: Curve25519.KeyAgreement.PrivateKey = .init(), name: String = "Phone",
                      source: String = "10.0.0.1") async throws -> (Peer, Device) {
        let (peer, _, proof) = try await joiner(f, link, key: key, source: source)
        try await peer.hello(deviceName: name, invitation: proof)
        let device = try #require(await f.devices.device(forKey: key.publicKey.rawRepresentation))
        return (peer, device)
    }

    /// A pending remote client (answered with `pairing`), as in `RemoteGateTests`.
    private func pending(_ f: RemoteFixture, key: Curve25519.KeyAgreement.PrivateKey = .init(), source: String = "10.0.0.1")
        async throws -> (Peer, SecureTransport, PairingInfo) {
        let (peer, secure, _) = try await f.remoteClient(key: key, source: source)
        let response = try await hello(peer, name: "iPad", invitation: nil)
        guard case .pairing(let info) = response else { throw PeerError.unexpected("\(response)") }
        return (peer, secure, info)
    }

    /// Publishes a marker notice and expects it to be the next event `local` receives (so nothing came before it).
    private func expectNothingElse(_ f: RemoteFixture, on local: Peer, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        await f.remote.invitations?.drainNotices()
        await f.store.publishNotice(.projectUpserted(project))
        #expect(try await local.event() == .projectUpserted(project), sourceLocation: sourceLocation)
    }

    // MARK: Redeeming

    @Test func validInvitationPairsTheDeviceAndAnswersWelcome() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let (invitation, link) = try await f.invite()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let (peer, secure, proof) = try await joiner(f, link, key: key)
        #expect(secure.invitationID == InvitationProofs.idBytes(token: link.token))
        // `hello` throws on anything but a welcome: no `pairing` answer came first.
        try await peer.hello(transport: "local", deviceName: "Pixel", invitation: proof)
        let devices = await f.devices.all()
        #expect(devices.count == 1)
        let device = try #require(devices.first)
        #expect(device.name == "Pixel")
        #expect(device.publicKey == key.publicKey.rawRepresentation.base64EncodedString())
        await f.remote.invitations?.drainNotices()
        #expect(device.kind == .test, "the kind it said hello as")
        let stored = Device(id: device.id, name: device.name, publicKey: device.publicKey, addedAt: device.addedAt, kind: .test)
        #expect(try await local.event() == .invitationResult(InvitationResult(id: invitation.id, outcome: .paired, device: stored)))
        #expect(try await local.event() == .devicesUpdated([stored.live(false)]))
        // Then admitted, it is published connected (#182).
        guard case .devicesUpdated(let connected) = try await local.event() else {
            Issue.record("expected the device list")
            return
        }
        #expect(connected.map(\.connected) == [true])
        // Handled as a known device: the handler sees the stamped hello.
        let hello = try #require(await f.handler.hellos.last)
        #expect(hello.transport == "remote")
        #expect(hello.deviceName == nil)
        #expect(try await peer.request(.accountList) == .accepted)
        #expect(await f.limiter.adoptedCount == 1)
        #expect(await f.limiter.preAuthCount == 0)
        #expect(await f.remote.pairing.pending == nil)
        #expect(await f.remote.invitations?.open == nil)
        #expect(await f.devices.all().first?.lastSeen != nil)
        await f.finish()
    }

    @Test func deviceNameIsSanitized() async throws {
        let f = try await RemoteFixture()
        let (_, link) = try await f.invite()
        let (_, device) = try await join(f, link, name: "\u{202E}Evil\u{0007}")
        #expect(device.name == "Evil")
        await f.finish()
    }

    @Test func secondJoinWithTheSameLinkIsRefusedUsedInTheHandshake() async throws {
        let f = try await RemoteFixture()
        let (_, link) = try await f.invite()
        try await join(f, link)
        let hellos = await f.handler.hellos.count
        #expect(await refusal(f, token: link.token, source: "10.0.0.2") == .invitationRefused(.used))
        #expect(await f.handler.hellos.count == hellos)
        #expect(await f.devices.all().count == 1)
        #expect(await f.remote.pairing.pending == nil)
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        await f.finish()
    }

    @Test func expiredInvitationFails() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let (invitation, link) = try await f.invite()
        // Only the invitation's timer sleeps on the clock yet (no remote connection).
        await f.clock.waitForSleepers(1)
        f.clock.advance(by: .seconds(300))
        await f.remote.invitations?.drainNotices()
        #expect(try await local.event() == .invitationResult(InvitationResult(id: invitation.id, outcome: .expired)))
        #expect(await refusal(f, token: link.token) == .invitationRefused(.expired))
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        #expect(await f.devices.all().isEmpty)
        try await expectNothingElse(f, on: local)
        await f.finish()
    }

    @Test func wrongTokenIsRefusedBeforeHelloAndLeavesTheInvitationOpen() async throws {
        let f = try await RemoteFixture()
        let (invitation, link) = try await f.invite()
        #expect(await refusal(f, token: Data(repeating: 7, count: link.token.count)) == .invitationRefused(.invalid))
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        #expect(await f.handler.methods.isEmpty)
        #expect(await f.remote.invitations?.open == invitation)
        #expect(await f.remote.pairing.pending == nil)
        #expect(await f.devices.all().isEmpty)
        try await join(f, link, source: "10.0.0.2")
        #expect(await f.devices.all().count == 1)
        await f.finish()
    }

    @Test func wrongProofOnAnInvitedConnectionFailsInvalidAndLeavesTheInvitationOpen() async throws {
        let f = try await RemoteFixture()
        let (invitation, link) = try await f.invite()
        let (peer, secure, _) = try await joiner(f, link)
        let hash = try #require(secure.handshakeHash)
        // The right id, a proof keyed with another token.
        let forged = InvitationProof(id: invitation.id, proof: InvitationProofs.proof(token: Data(repeating: 7, count: link.token.count), handshakeHash: hash))
        #expect(code(try await hello(peer, invitation: forged)) == .invitationInvalid)
        #expect(await peer.closes())
        #expect(await f.remote.invitations?.open == invitation)
        #expect(await f.remote.pairing.pending == nil)
        #expect(await f.devices.all().isEmpty)
        try await join(f, link, source: "10.0.0.2")
        #expect(await f.devices.all().count == 1)
        await f.finish()
    }

    @Test func helloForAnotherIdThanTheHandshakesFailsInvalid() async throws {
        let f = try await RemoteFixture()
        let (invitation, link) = try await f.invite()
        let (peer, secure, _) = try await joiner(f, link)
        // A proof that checks out for its own token, but not the invitation the handshake authenticated.
        let other = proof(Data(repeating: 9, count: link.token.count), hash: try #require(secure.handshakeHash))
        #expect(code(try await hello(peer, invitation: other)) == .invitationInvalid)
        #expect(await peer.closes())
        #expect(await f.remote.invitations?.open == invitation)
        #expect(await f.devices.all().isEmpty)
        await f.finish()
    }

    @Test func cancelledInvitationFailsInvalid() async throws {
        let f = try await RemoteFixture()
        let (invitation, link) = try await f.invite()
        #expect(await f.remote.handle(.invitationCancel(id: invitation.id)) == .accepted)
        #expect(await refusal(f, token: link.token) == .invitationRefused(.invalid))
        #expect(await f.devices.all().isEmpty)
        await f.finish()
    }

    @Test func replacedInvitationFailsAndTheNewOneWorks() async throws {
        let f = try await RemoteFixture()
        let (_, old) = try await f.invite()
        let (_, new) = try await f.invite()
        #expect(await refusal(f, token: old.token) == .invitationRefused(.invalid))
        try await join(f, new, source: "10.0.0.2")
        #expect(await f.devices.all().count == 1)
        await f.finish()
    }

    @Test func aValidProofOnAPlainHandshakeFailsInvalidAndLeavesTheInvitationOpen() async throws {
        let f = try await RemoteFixture()
        let (invitation, link) = try await f.invite()
        // The right token's proof on this very handshake, but the handshake never proved the token (#176).
        let (peer, secure, proof) = try await joiner(f, link, plain: true)
        #expect(secure.invitationID == nil)
        #expect(code(try await hello(peer, invitation: proof)) == .invitationInvalid)
        #expect(await peer.closes())
        #expect(await f.remote.invitations?.open == invitation)
        #expect(await f.remote.pairing.pending == nil)
        #expect(await f.devices.all().isEmpty)
        try await join(f, link, source: "10.0.0.2")
        #expect(await f.devices.all().count == 1)
        await f.finish()
    }

    @Test func noInvitationsAtAllRefusesAnInvitedHandshakeAsInvalid() async throws {
        let f = try await RemoteFixture()
        #expect(await refusal(f, token: Data(repeating: 3, count: 16)) == .invitationRefused(.invalid))
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        await f.finish()
    }

    @Test func proofFromAnotherHandshakeIsRejected() async throws {
        let f = try await RemoteFixture()
        let (invitation, link) = try await f.invite()
        // A relay: its own Noise endpoint toward the victim (responder) and toward the host (initiator), each leg its
        // own handshake.
        let victimKey = Curve25519.KeyAgreement.PrivateKey()
        let (victimEnd, relayEnd) = LoopbackTransport.pair()
        let victim = SecureTransport(base: victimEnd, role: .initiator, staticKey: victimKey)
        let towardVictim = SecureTransport(base: relayEnd, role: .responder, staticKey: .init())
        async let victimStarted: Void = victim.start()
        async let relayStarted: Void = towardVictim.start()
        _ = try await (victimStarted, relayStarted)
        let victimHash = try #require(victim.handshakeHash)
        #expect(towardVictim.handshakeHash == victimHash)
        // The victim computes its proof on its own leg; the relay forwards it as-is on its leg to the host.
        let forwarded = proof(link.token, hash: victimHash)
        let (towardHost, hostLeg, _) = try await f.remoteClient()
        let hostHash = try #require(hostLeg.handshakeHash)
        #expect(victimHash != hostHash)
        #expect(code(try await hello(towardHost, invitation: forwarded)) == .invitationInvalid)
        #expect(await towardHost.closes())
        #expect(await f.remote.invitations?.open == invitation)
        #expect(await f.devices.all().isEmpty)

        // Replay: a proof seen on an earlier connection (valid for that hash only) re-sent on a new one, even an invited
        // one (the proof still binds the handshake hash).
        let (earlier, _, captured) = try await joiner(f, link, source: "10.0.0.2")
        #expect(code(try await hello(earlier, version: 16, invitation: captured)) == .versionMismatch)
        earlier.transport.cancel()
        let (replayer, _, _) = try await f.remoteClient(source: "10.0.0.3", invitation: link.token)
        #expect(code(try await hello(replayer, invitation: captured)) == .invitationInvalid)
        #expect(await replayer.closes())
        #expect(await f.remote.invitations?.open == invitation)

        // The victim, connecting directly, still joins.
        victim.cancel()
        towardVictim.cancel()
        try await join(f, link, key: victimKey, source: "10.0.0.4")
        #expect(await f.devices.all().count == 1)
        await f.finish()
    }

    // MARK: Order of the checks

    /// #433: an invited device is stored with the kind it said hello as, so no device list ever shows it without one
    /// (and its admitted hello changes nothing more).
    @Test func anInvitedDeviceIsStoredWithItsKind() async throws {
        let f = try await RemoteFixture()
        var events = f.hub.subscribe().makeAsyncIterator()
        let (_, link) = try await f.invite()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let (peer, _, proof) = try await joiner(f, link, key: key)
        try await peer.hello(deviceName: "Phone", invitation: proof, kind: .ios)
        #expect(await f.devices.device(forKey: key.publicKey.rawRepresentation)?.kind == .ios)
        let marker = Project(id: ProjectID(host: HostID(rawValue: "t"), local: "marker"), name: "marker", path: "/m", isGitRepository: false)
        await f.remote.invitations?.drainNotices()
        await f.store.publishNotice(.projectUpserted(marker))
        var lists: [[Device]] = []
        while let event = await events.next(), event.event != .projectUpserted(marker) {
            if case .devicesUpdated(let list) = event.event { lists.append(list) }
        }
        #expect(!lists.isEmpty)
        #expect(lists.allSatisfy { $0.map(\.kind) == [.ios] }, "\(lists)")
        await f.finish()
    }

    @Test func knownKeyWithAnInvitationIsAnOrdinaryConnect() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (invitation, link) = try await f.invite()
        let (peer, _, proof) = try await joiner(f, link, key: key)
        try await peer.hello(deviceName: "Other", invitation: proof)
        #expect(await f.remote.invitations?.open == invitation)
        #expect(await f.devices.all().count == 1)
        #expect(await f.devices.all().first?.name == "Phone")
        // Its connect publishes it connected (#182), and nothing about the invitation follows.
        guard case .devicesUpdated(let list) = try await local.event() else {
            Issue.record("expected the device list")
            return
        }
        #expect(list.map(\.connected) == [true])
        try await expectNothingElse(f, on: local)
        // Still redeemable by another key.
        try await join(f, link, source: "10.0.0.2")
        #expect(await f.devices.all().count == 2)
        await f.finish()
    }

    @Test func invitedPairingWorksWhileThePendingSlotIsBusy() async throws {
        let f = try await RemoteFixture()
        let (holder, _, info) = try await pending(f, source: "10.0.0.2")
        #expect(await f.remote.pairing.pending?.id == info.id)
        let (_, link) = try await f.invite()
        try await join(f, link)
        #expect(await f.devices.all().count == 1)
        #expect(await f.remote.pairing.pending?.id == info.id)
        // The holder is still pending.
        #expect(try await holder.requestBeforeAnyEvent(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios))) == .pairing(info))
        await f.finish()
    }

    @Test func uninvitedPairingWorksWhileAnInvitationIsOpen() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let (invitation, _) = try await f.invite()
        let (_, _, info) = try await pending(f)
        #expect(try await local.event() == .pairingRequested(info))
        #expect(await f.remote.invitations?.open == invitation)
        await f.finish()
    }

    @Test func invitationOnlyRefusesUninvitedUnknownDevices() async throws {
        let f = try await RemoteFixture(invitationOnly: true)
        let local = try await f.local()
        let (stranger, _, _) = try await f.remoteClient()
        #expect(code(try await hello(stranger, invitation: nil)) == .notPaired)
        #expect(await stranger.closes())
        #expect(await f.remote.pairing.pending == nil)
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        try await expectNothingElse(f, on: local)
        // An invited unknown device still pairs.
        let (_, link) = try await f.invite()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let (invited, _) = try await join(f, link, key: key, source: "10.0.0.2")
        invited.transport.cancel()
        // And a known one still connects, without an invitation.
        let (known, _, _) = try await f.remoteClient(key: key, source: "10.0.0.3")
        try await known.hello()
        #expect(try await known.request(.accountList) == .accepted)
        await f.finish()
    }

    @Test func invitationOnPendingConnectionIsIgnored() async throws {
        let f = try await RemoteFixture()
        let (invitation, link) = try await f.invite()
        let (peer, secure, info) = try await pending(f)
        let late = proof(link.token, hash: try #require(secure.handshakeHash))
        #expect(try await hello(peer, invitation: late) == .pairing(info))
        #expect(await f.remote.invitations?.open == invitation)
        #expect(await f.devices.all().isEmpty)
        #expect(await f.remote.pairing.pending?.id == info.id)
        await f.finish()
    }

    @Test func versionMismatchIsCheckedBeforeTheInvitation() async throws {
        let f = try await RemoteFixture()
        let (invitation, link) = try await f.invite()
        let (peer, _, proof) = try await joiner(f, link)
        #expect(code(try await hello(peer, version: 16, invitation: proof)) == .versionMismatch)
        #expect(await f.remote.invitations?.open == invitation)
        #expect(await f.devices.all().isEmpty)
        // The connection stays open, as for any version mismatch: the right version then redeems.
        try await peer.hello(deviceName: "Phone", invitation: proof)
        #expect(await f.devices.all().count == 1)
        await f.finish()
    }

    @Test func helloWithoutProofButWithInvitationOpenBehavesAsToday() async throws {
        let f = try await RemoteFixture()
        let (invitation, _) = try await f.invite()
        let (_, _, info) = try await pending(f)
        #expect(await f.remote.pairing.pending?.id == info.id)
        #expect(await f.remote.invitations?.open == invitation)
        #expect(await f.devices.all().isEmpty)
        await f.finish()
    }

    @Test func invitedConnectionIsStillBoundByTheHelloDeadline() async throws {
        let f = try await RemoteFixture()
        let (invitation, link) = try await f.invite()
        let (peer, _, proof) = try await joiner(f, link)
        #expect(code(try await hello(peer, version: 16, invitation: proof)) == .versionMismatch)
        // The invitation's timer and the connection's hello deadline.
        await f.clock.waitForSleepers(2)
        f.clock.advance(by: .seconds(15))
        #expect(await peer.closes())
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        #expect(await f.remote.invitations?.open == invitation)
        await f.finish()
    }

    @Test func redemptionStoreFailurePublishesCancelledAndClosesTheConnection() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        // A directory where the devices file goes makes the atomic replace fail.
        try FileManager.default.createDirectory(at: f.temp.url.appending(path: "remote/devices.json"), withIntermediateDirectories: true)
        let (invitation, link) = try await f.invite()
        let (peer, _, proof) = try await joiner(f, link)
        let response = try await hello(peer, invitation: proof)
        let failed = code(response)
        #expect(failed != nil)
        #expect(failed != .invitationUsed)
        // The store's error carries file paths; the joiner must not see them.
        if case .failure(let error) = response {
            #expect(error.message == "Couldn't save the device.")
            #expect(!error.message.contains(f.temp.url.path))
        }
        #expect(await peer.closes())
        await f.remote.invitations?.drainNotices()
        #expect(try await local.event() == .invitationResult(InvitationResult(id: invitation.id, outcome: .cancelled)))
        #expect(await f.devices.all().isEmpty)
        #expect(await f.remote.pairing.pending == nil)
        #expect(await refusal(f, token: link.token, source: "10.0.0.2") == .invitationRefused(.used))
        try await expectNothingElse(f, on: local)
        await f.finish()
    }
}
