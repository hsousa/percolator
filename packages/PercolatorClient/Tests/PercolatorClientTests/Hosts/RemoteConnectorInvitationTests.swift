import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `RemoteConnector` pairing from an invitation: the invited (PSK) handshake (#176), the proof bound to the handshake,
/// the token never shown to another key, and the host's verdicts (in the handshake or at hello).
@Suite(.timeLimit(.minutes(1))) struct RemoteConnectorInvitationTests {
    private static let a = URL(string: "ws://192.168.1.5:7777")!
    private static let b = URL(string: "wss://studio.example.com/percolator")!
    private static let token = Data((0..<16).map { UInt8($0 * 7 + 1) })

    /// A host checking the proof as the real one does: a welcome for a valid proof, `invitationInvalid` otherwise.
    private static func verifyingHost(_ routes: [URL: FakeRemoteDaemon.Route] = [:]) -> FakeRemoteDaemon {
        FakeRemoteDaemon(routes: routes, tokens: [token]) { context in
            guard let invitation = context.message.invitation else { return [.respond(.welcome(FakeRemoteDaemon.welcome()))] }
            let valid = invitation.id == InvitationProofs.id(token: token)
                && InvitationProofs.verify(proof: invitation.proof, token: token, handshakeHash: context.handshakeHash)
            return valid ? [.respond(.welcome(FakeRemoteDaemon.welcome()))] : [failure(.invitationInvalid)]
        }
    }

    private static func failure(_ code: ProtocolError.Code) -> FakeRemoteDaemon.Action {
        .respond(.failure(ProtocolError(code: code, message: code.rawValue)))
    }

    private static func box(for daemon: FakeRemoteDaemon, forKnownHost: Bool = false) -> PairingInvitationBox {
        PairingInvitationBox(PairingInvitation(token: token, hostKey: daemon.hostKey.publicKey.rawRepresentation)!, forKnownHost: forKnownHost)
    }

    private static func connector(
        _ daemon: FakeRemoteDaemon, routes: [URL] = [a], invitation: PairingInvitationBox?, pins: PinBox = PinBox(),
        handshakeTimeout: Duration = .seconds(10), worked: RouteLog = RouteLog(), status: StatusLog = StatusLog()
    ) -> RemoteConnector {
        RemoteConnector(
            hostID: "h-00000001", routes: { routes }, identity: DeviceIdentity(secrets: InMemorySecretStore()),
            pinnedKey: { pins.read() }, pin: { try pins.write($0) }, deviceName: "Laptop", clientKind: .test,
            // Routes start one after another (a failure starts the next): these tests are about each route's outcome.
            handshakeTimeout: handshakeTimeout, routeStagger: .seconds(30), dialer: daemon.dialer, invitation: invitation,
            routeWorked: worked.callback, status: status.callback
        )
    }

    private static func allClosed(_ daemon: FakeRemoteDaemon) -> Bool {
        daemon.clientEnds.allSatisfy { $0.cancelCount > 0 }
    }

    // MARK: Valid

    @Test(.timeLimit(.minutes(1)))
    func aValidInvitationIsWelcomedWithoutAPairingCode() async throws {
        let daemon = Self.verifyingHost()
        let box = Self.box(for: daemon)
        let pins = PinBox([daemon.hostKeyBase64])
        let status = StatusLog()
        let worked = RouteLog()
        let link = try await Self.connector(daemon, invitation: box, pins: pins, worked: worked, status: status).connect()
        #expect(link.welcome == FakeRemoteDaemon.welcome())
        let hello = try #require(daemon.hellos(0).first)
        let proof = try #require(hello.invitation)
        #expect(proof.id == InvitationProofs.id(token: Self.token))
        #expect(InvitationProofs.verify(proof: proof.proof, token: Self.token, handshakeHash: try #require(daemon.handshakeHash(0))))
        #expect(daemon.hellos(0).count == 1)
        #expect(daemon.invitationID(0) == InvitationProofs.idBytes(token: Self.token), "the invited handshake")
        #expect(status.all == [.connecting, .connected], "no pairing code is shown")
        #expect(box.invitation == nil, "the token is discarded after the welcome")
        #expect(worked.all == [Self.a])
        #expect(pins.written.isEmpty, "the key pinned at add time stays")
        await link.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnpinnedInvitedHostIsPinnedAfterTheWelcome() async throws {
        let daemon = Self.verifyingHost()
        let pins = PinBox()
        try await Self.connector(daemon, invitation: Self.box(for: daemon), pins: pins).connect().close()
        #expect(pins.written == [daemon.hostKeyBase64])
    }

    @Test(.timeLimit(.minutes(1)))
    func theProofIsBoundToEachHandshake() async throws {
        // A spent token (gone from the box) is never sent again: the next connect is an ordinary hello.
        let daemon = Self.verifyingHost()
        let box = Self.box(for: daemon)
        let connector = Self.connector(daemon, invitation: box)
        try await connector.connect().close()
        try await connector.connect().close()
        #expect(daemon.hellos(0).first?.invitation != nil)
        #expect(daemon.hellos(1).first?.invitation == nil)
        #expect(daemon.invitationID(0) != nil)
        #expect(daemon.handshakeHash(1) != nil)
        #expect(daemon.invitationID(1) == nil, "a spent token's next connect is a plain handshake")
    }

    @Test(.timeLimit(.minutes(1)))
    func aDiscardedInvitationConnectsAsBefore() async throws {
        let daemon = Self.verifyingHost()
        let box = Self.box(for: daemon)
        box.discard()
        try await Self.connector(daemon, invitation: box).connect().close()
        #expect(daemon.invitationID(0) == nil)
        #expect(daemon.hellos(0) == [Hello(
            protocolVersion: ProtocolVersion.current, clientKind: .test, transport: "remote", deviceName: "Laptop", minimumPeer: ProtocolVersion.minimumPeer)])
    }

    // MARK: Host verdicts

    @Test(.timeLimit(.minutes(1)), arguments: [
        (ProtocolError.Code.invitationExpired, RemoteInvitationError.expired, RemoteHostStatus.invitationExpired),
        (.invitationUsed, .used, .invitationUsed),
        (.invitationInvalid, .invalid, .invitationInvalid),
    ])
    func aRefusedInvitationIsPermanentAndDiscardsTheToken(code: ProtocolError.Code, expected: RemoteInvitationError, shown: RemoteHostStatus) async throws {
        let daemon = FakeRemoteDaemon(tokens: [Self.token]) { _ in [Self.failure(code), .close] }
        let box = Self.box(for: daemon)
        let status = StatusLog()
        let error = await #expect(throws: expected) {
            try await Self.connector(daemon, routes: [Self.a, Self.b], invitation: box, status: status).connect().close()
        }
        #expect(((error as (any Error)?) is any PermanentConnectError))
        #expect(box.invitation == nil)
        #expect(status.all == [.connecting, shown])
        #expect(daemon.dials.map(\.url) == [Self.a], "a verdict is final: no other route is tried")
        #expect(Self.allClosed(daemon))
    }

    @Test(.timeLimit(.minutes(1)))
    func aPairingAnswerToAnInvitedHelloIsUnexpected() async throws {
        let info = PairingInfo(id: "p", code: FakeRemoteDaemon.ownCode, deviceName: "Laptop", expiresAt: Date().addingTimeInterval(120))
        let daemon = FakeRemoteDaemon(tokens: [Self.token]) { _ in [.respond(.pairing(info))] }
        let box = Self.box(for: daemon)
        let status = StatusLog()
        await #expect(throws: RemoteConnectError.unexpectedResponse) {
            try await Self.connector(daemon, invitation: box, status: status).connect().close()
        }
        #expect(status.all == [.connecting], "no pairing code is shown")
        #expect(box.invitation != nil, "the host didn't take the invitation")
        #expect(Self.allClosed(daemon))
    }

    // MARK: Refused in the handshake

    private static func hostOriginConnector(
        _ daemon: FakeRemoteDaemon, routes: [RemoteRoute], invitation: PairingInvitationBox, pins: PinBox = PinBox(),
        status: StatusLog = StatusLog()
    ) -> RemoteConnector {
        RemoteConnector(
            hostID: "h-00000001", remoteRoutes: { routes }, identity: DeviceIdentity(secrets: InMemorySecretStore()),
            pinnedKey: { pins.read() }, pin: { try pins.write($0) }, deviceName: "Laptop", clientKind: .test, routeStagger: .seconds(30),
            dialer: daemon.dialer, invitation: invitation, status: status.callback
        )
    }

    @Test(.timeLimit(.minutes(1)), arguments: [
        (InvitationRefusal.expired, RemoteInvitationError.expired, RemoteHostStatus.invitationExpired),
        (.used, .used, .invitationUsed),
        (.invalid, .invalid, .invitationInvalid),
    ])
    func aRefusedHandshakeIsTheInvitationsVerdictWhenNoRouteWorks(
        reason: InvitationRefusal, expected: RemoteInvitationError, shown: RemoteHostStatus
    ) async throws {
        let daemon = Self.verifyingHost([Self.a: .refuseInvitation(reason), Self.b: .refuse])
        let box = Self.box(for: daemon)
        let status = StatusLog()
        let error = await #expect(throws: expected) {
            try await Self.connector(daemon, routes: [Self.a, Self.b], invitation: box, status: status).connect().close()
        }
        #expect(((error as (any Error)?) is any PermanentConnectError))
        #expect(box.invitation == nil)
        #expect(status.all == [.connecting, shown])
        #expect(daemon.dials.map(\.url) == [Self.a, Self.b], "a refusal is unauthenticated: the other routes are still tried")
        #expect(daemon.hellos(0).isEmpty)
        #expect(Self.allClosed(daemon))
    }

    @Test(.timeLimit(.minutes(1)))
    func aRouteThatWorksWinsOverARefusal() async throws {
        let daemon = Self.verifyingHost([Self.a: .refuseInvitation(.used)])
        let box = Self.box(for: daemon)
        let status = StatusLog()
        let worked = RouteLog()
        let link = try await Self.connector(daemon, routes: [Self.a, Self.b], invitation: box, worked: worked, status: status).connect()
        #expect(worked.all == [Self.b])
        #expect(daemon.invitationID(1) == InvitationProofs.idBytes(token: Self.token))
        #expect(status.all == [.connecting, .connected])
        #expect(box.invitation == nil, "spent by the welcome")
        await link.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aChangedKeyOutranksARefusal() async throws {
        let other = Curve25519.KeyAgreement.PrivateKey()
        let daemon = Self.verifyingHost([Self.a: .refuseInvitation(.expired), Self.b: .serve(key: other)])
        let box = Self.box(for: daemon)
        let expected = daemon.hostKeyBase64
        let actual = other.publicKey.rawRepresentation.base64EncodedString()
        await #expect(throws: RemoteTrustError.hostKeyMismatch(expected: expected, actual: actual)) {
            try await Self.connector(daemon, routes: [Self.a, Self.b], invitation: box, pins: PinBox([expected])).connect().close()
        }
        #expect(box.invitation != nil, "no verdict was reported, so the token is kept")
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusalOnAHostOriginRouteIsStillTheVerdict() async throws {
        // An invitation link's routes are host-origin: a refusal there counts like on a typed one.
        let daemon = Self.verifyingHost([Self.a: .refuseInvitation(.used)])
        let box = Self.box(for: daemon)
        await #expect(throws: RemoteInvitationError.used) {
            try await Self.hostOriginConnector(daemon, routes: [RemoteRoute(url: Self.a, hostOrigin: true)], invitation: box).connect().close()
        }
        #expect(box.invitation == nil)
    }

    // MARK: Known host, stale link

    @Test(.timeLimit(.minutes(1)), arguments: InvitationRefusal.allCases)
    func aStaleLinkForAKnownHostConnectsThePlainWay(reason: InvitationRefusal) async throws {
        // A paired device reopened a used or expired link for its own host: the host refuses the invited handshake
        // (it can't tell the device yet), and the same connect goes on with the plain handshake.
        let daemon = Self.verifyingHost([Self.a: .refuseInvitation(reason), Self.b: .refuse])
        let box = Self.box(for: daemon, forKnownHost: true)
        let status = StatusLog()
        let worked = RouteLog()
        let pins = PinBox([daemon.hostKeyBase64])
        let link = try await Self.connector(
            daemon, routes: [Self.a, Self.b], invitation: box, pins: pins, worked: worked, status: status
        ).connect()
        #expect(link.welcome == FakeRemoteDaemon.welcome())
        #expect(daemon.dials.map(\.url) == [Self.a, Self.b, Self.a], "every route refused or down, then again the plain way")
        #expect(daemon.invitationID(2) == nil, "the retry is a plain handshake")
        #expect(daemon.hellos(2) == [Hello(
            protocolVersion: ProtocolVersion.current, clientKind: .test, transport: "remote", deviceName: "Laptop", minimumPeer: ProtocolVersion.minimumPeer)])
        #expect(box.invitation == nil, "the stale token is dropped")
        #expect(status.all == [.connecting, .connected], "no verdict is shown")
        #expect(worked.all == [Self.a])
        #expect(pins.written.isEmpty)
        await link.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStaleLinkForAKnownHostStillNeedsThePinnedKey() async throws {
        // The refusal is unauthenticated: the plain retry still has to show the pinned key.
        let other = Curve25519.KeyAgreement.PrivateKey()
        let daemon = Self.verifyingHost([Self.a: .refuseInvitation(.used)])
        let box = Self.box(for: daemon, forKnownHost: true)
        let pinned = other.publicKey.rawRepresentation.base64EncodedString()
        await #expect(throws: RemoteTrustError.hostKeyMismatch(expected: pinned, actual: daemon.hostKeyBase64)) {
            try await Self.connector(daemon, invitation: box, pins: PinBox([pinned])).connect().close()
        }
        #expect(daemon.dials.count == 2)
        await daemon.settle()
        #expect(daemon.hellos(1).isEmpty, "nothing is sent to another key")
    }

    @Test(.timeLimit(.minutes(1)))
    func aKnownHostsWorkingInvitationIsStillUsed() async throws {
        // `forKnownHost` changes only what a refusal means: a valid invitation is presented and spent as usual.
        let daemon = Self.verifyingHost()
        let box = Self.box(for: daemon, forKnownHost: true)
        try await Self.connector(daemon, invitation: box, pins: PinBox([daemon.hostKeyBase64])).connect().close()
        #expect(daemon.dials.count == 1)
        #expect(daemon.invitationID(0) == InvitationProofs.idBytes(token: Self.token))
        #expect(daemon.hellos(0).first?.invitation != nil)
        #expect(box.invitation == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedInvitedHandshakeWithTheRightHostIsRetryableAndKeepsTheToken() async throws {
        // The host knows the id but its PSK doesn't match (no verdict): an ordinary handshake failure.
        let daemon = Self.verifyingHost([Self.a: .wrongPSK])
        let box = Self.box(for: daemon)
        let error = await #expect(throws: SecureTransportError.self) {
            try await Self.connector(daemon, invitation: box).connect().close()
        }
        #expect(!((error as (any Error)?) is any PermanentConnectError))
        #expect(box.invitation != nil)
        await daemon.settle()
        #expect(daemon.hellos(0).isEmpty)
    }

    // MARK: Key

    @Test(.timeLimit(.minutes(1)))
    func aRouteWithAnotherKeyGetsNoHelloAtAll() async throws {
        let daemon = Self.verifyingHost()
        let invited = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        let box = PairingInvitationBox(try #require(PairingInvitation(token: Self.token, hostKey: invited)))
        let status = StatusLog()
        let expected = invited.base64EncodedString()
        await #expect(throws: RemoteTrustError.hostKeyMismatch(expected: expected, actual: daemon.hostKeyBase64)) {
            try await Self.connector(daemon, invitation: box, status: status).connect().close()
        }
        await daemon.settle()
        #expect(daemon.hellos(0).isEmpty)
        #expect(Self.allClosed(daemon))
        #expect(status.all == [.connecting, .hostKeyChanged(expected: expected, actual: daemon.hostKeyBase64)])
        #expect(box.invitation != nil, "never presented, so never spent")
    }

    @Test(.timeLimit(.minutes(1)))
    func anotherKeyOnALinksRouteIsTheWrongMac() async throws {
        // A link's routes are host-origin, but while its invitation is unspent they came with its key: another key
        // there is the key problem ("Wrong Mac answered"), not an unreachable route to retry.
        let daemon = Self.verifyingHost()
        let invited = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        let box = PairingInvitationBox(try #require(PairingInvitation(token: Self.token, hostKey: invited)))
        let expected = invited.base64EncodedString()
        let status = StatusLog()
        let routes = [RemoteRoute(url: Self.a, hostOrigin: true), RemoteRoute(url: Self.b, hostOrigin: true)]
        await #expect(throws: RemoteTrustError.hostKeyMismatch(expected: expected, actual: daemon.hostKeyBase64)) {
            try await Self.hostOriginConnector(daemon, routes: routes, invitation: box, pins: PinBox([expected]), status: status)
                .connect().close()
        }
        await daemon.settle()
        #expect(daemon.hellos(0).isEmpty && daemon.hellos(1).isEmpty, "nothing is sent to another key")
        #expect(status.all == [.connecting, .hostKeyChanged(expected: expected, actual: daemon.hostKeyBase64)])
        #expect(box.invitation != nil, "never presented, so never spent")
        #expect(Self.allClosed(daemon))
    }

    @Test(.timeLimit(.minutes(1)))
    func anotherKeyOnAKnownHostsHostOriginRouteIsStillUnreachable() async throws {
        // A re-invite (`forKnownHost`) keeps the host's older host-origin routes: one now answered by another machine
        // is unreachable, as without an invitation (#178), never a changed key.
        let daemon = Self.verifyingHost([Self.a: .serve(key: Curve25519.KeyAgreement.PrivateKey())])
        let box = Self.box(for: daemon, forKnownHost: true)
        let status = StatusLog()
        await #expect(throws: RemoteConnectError.unexpectedHostKey) {
            try await Self.hostOriginConnector(
                daemon, routes: [RemoteRoute(url: Self.a, hostOrigin: true)], invitation: box, pins: PinBox([daemon.hostKeyBase64]),
                status: status
            ).connect().close()
        }
        #expect(status.all == [.connecting])
        #expect(box.invitation != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func theTokenIsNeverPresentedToAMismatchingRoute() async throws {
        let daemon = Self.verifyingHost([Self.a: .serve(key: Curve25519.KeyAgreement.PrivateKey())])
        let box = Self.box(for: daemon)
        let worked = RouteLog()
        let link = try await Self.connector(daemon, routes: [Self.a, Self.b], invitation: box, worked: worked).connect()
        #expect(daemon.hellos(0).isEmpty)
        #expect(daemon.hellos(1).first?.invitation != nil)
        #expect(worked.all == [Self.b])
        #expect(box.invitation == nil)
        await link.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func unreachableRoutesKeepTheInvitationAndAreRetryable() async throws {
        let daemon = Self.verifyingHost([Self.a: .refuse, Self.b: .silent])
        let box = Self.box(for: daemon)
        let error = await #expect(throws: SecureTransportError.handshakeTimeout) {
            try await Self.connector(daemon, routes: [Self.a, Self.b], invitation: box, handshakeTimeout: .milliseconds(200)).connect().close()
        }
        #expect(!((error as (any Error)?) is any PermanentConnectError))
        #expect(box.invitation != nil)
    }

    // MARK: Model

    @Test func anInvitationComesFromALink() throws {
        let key = Data(repeating: 3, count: 32)
        let link = PairingLink(scheme: PairingLink.debugScheme, hostKey: key, token: Self.token, expiresAt: Date(), hostName: "Studio", urls: [Self.a.absoluteString])
        let invitation = try #require(PairingInvitation(link: link))
        #expect(invitation.token == Self.token)
        #expect(invitation.hostKey == key)
    }

    @Test func anInvitationNeedsAFullTokenAndKey() {
        // Anything else could never key the invited handshake (and must not quietly pair the ordinary way).
        let key = Data(repeating: 3, count: 32)
        #expect(PairingInvitation(token: Self.token.prefix(15), hostKey: key) == nil)
        #expect(PairingInvitation(token: Self.token + Data([0]), hostKey: key) == nil)
        #expect(PairingInvitation(token: Data(), hostKey: key) == nil)
        #expect(PairingInvitation(token: Self.token, hostKey: key.prefix(31)) == nil)
        let link = PairingLink(scheme: PairingLink.debugScheme, hostKey: key, token: Data([1]), expiresAt: Date(), hostName: nil, urls: [Self.a.absoluteString])
        #expect(PairingInvitation(link: link) == nil)
    }

    @MainActor @Test func invitationErrorsMapToTheirStatuses() {
        #expect(HostConnection.status(for: RemoteInvitationError.expired) == .invitationExpired)
        #expect(HostConnection.status(for: RemoteInvitationError.used) == .invitationUsed)
        #expect(HostConnection.status(for: RemoteInvitationError.invalid) == .invitationInvalid)
        #expect(HostConnection.status(for: RemoteTrustError.pairingDenied) == .pairingDenied)
    }
}
