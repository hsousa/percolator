import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `RemoteConnector` pairing from an invitation: the proof bound to the handshake, the token never shown to another
/// key, and the host's verdicts.
@Suite struct RemoteConnectorInvitationTests {
    private static let a = URL(string: "ws://192.168.1.5:7777")!
    private static let b = URL(string: "wss://studio.example.com/percolator")!
    private static let token = Data((0..<16).map { UInt8($0 * 7 + 1) })

    /// A host checking the proof as the real one does: a welcome for a valid proof, `invitationInvalid` otherwise.
    private static func verifyingHost(_ routes: [URL: FakeRemoteDaemon.Route] = [:]) -> FakeRemoteDaemon {
        FakeRemoteDaemon(routes: routes) { context in
            guard let invitation = context.message.invitation else { return [.respond(.welcome(FakeRemoteDaemon.welcome()))] }
            let valid = invitation.id == InvitationProofs.id(token: token)
                && InvitationProofs.verify(proof: invitation.proof, token: token, handshakeHash: context.handshakeHash)
            return valid ? [.respond(.welcome(FakeRemoteDaemon.welcome()))] : [failure(.invitationInvalid)]
        }
    }

    private static func failure(_ code: ProtocolError.Code) -> FakeRemoteDaemon.Action {
        .respond(.failure(ProtocolError(code: code, message: code.rawValue)))
    }

    private static func box(for daemon: FakeRemoteDaemon) -> PairingInvitationBox {
        PairingInvitationBox(PairingInvitation(token: token, hostKey: daemon.hostKey.publicKey.rawRepresentation))
    }

    private static func connector(
        _ daemon: FakeRemoteDaemon, routes: [URL] = [a], invitation: PairingInvitationBox?, pins: PinBox = PinBox(),
        handshakeTimeout: Duration = .seconds(10), worked: RouteLog = RouteLog(), status: StatusLog = StatusLog()
    ) -> RemoteConnector {
        RemoteConnector(
            hostID: "h-00000001", routes: { routes }, identity: DeviceIdentity(secrets: InMemorySecretStore()),
            pinnedKey: { pins.read() }, pin: { try pins.write($0) }, deviceName: "Laptop", clientKind: .test,
            handshakeTimeout: handshakeTimeout, dialer: daemon.dialer, invitation: invitation,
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
    }

    @Test(.timeLimit(.minutes(1)))
    func aDiscardedInvitationConnectsAsBefore() async throws {
        let daemon = Self.verifyingHost()
        let box = Self.box(for: daemon)
        box.discard()
        try await Self.connector(daemon, invitation: box).connect().close()
        #expect(daemon.hellos(0) == [Hello(protocolVersion: ProtocolVersion.current, clientKind: .test, transport: "remote", deviceName: "Laptop")])
    }

    // MARK: Host verdicts

    @Test(.timeLimit(.minutes(1)), arguments: [
        (ProtocolError.Code.invitationExpired, RemoteInvitationError.expired, RemoteHostStatus.invitationExpired),
        (.invitationUsed, .used, .invitationUsed),
        (.invitationInvalid, .invalid, .invitationInvalid),
    ])
    func aRefusedInvitationIsPermanentAndDiscardsTheToken(code: ProtocolError.Code, expected: RemoteInvitationError, shown: RemoteHostStatus) async throws {
        let daemon = FakeRemoteDaemon { _ in [Self.failure(code), .close] }
        let box = Self.box(for: daemon)
        let status = StatusLog()
        let error = await #expect(throws: expected) {
            _ = try await Self.connector(daemon, routes: [Self.a, Self.b], invitation: box, status: status).connect()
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
        let daemon = FakeRemoteDaemon { _ in [.respond(.pairing(info))] }
        let box = Self.box(for: daemon)
        let status = StatusLog()
        await #expect(throws: RemoteConnectError.unexpectedResponse) {
            _ = try await Self.connector(daemon, invitation: box, status: status).connect()
        }
        #expect(status.all == [.connecting], "no pairing code is shown")
        #expect(box.invitation != nil, "the host didn't take the invitation")
        #expect(Self.allClosed(daemon))
    }

    // MARK: Key

    @Test(.timeLimit(.minutes(1)))
    func aRouteWithAnotherKeyGetsNoHelloAtAll() async throws {
        let daemon = Self.verifyingHost()
        let invited = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        let box = PairingInvitationBox(PairingInvitation(token: Self.token, hostKey: invited))
        let status = StatusLog()
        let expected = invited.base64EncodedString()
        await #expect(throws: RemoteTrustError.hostKeyMismatch(expected: expected, actual: daemon.hostKeyBase64)) {
            _ = try await Self.connector(daemon, invitation: box, status: status).connect()
        }
        await daemon.settle()
        #expect(daemon.hellos(0).isEmpty)
        #expect(Self.allClosed(daemon))
        #expect(status.all == [.connecting, .hostKeyChanged(expected: expected, actual: daemon.hostKeyBase64)])
        #expect(box.invitation != nil, "never presented, so never spent")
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
            _ = try await Self.connector(daemon, routes: [Self.a, Self.b], invitation: box, handshakeTimeout: .milliseconds(200)).connect()
        }
        #expect(!((error as (any Error)?) is any PermanentConnectError))
        #expect(box.invitation != nil)
    }

    // MARK: Model

    @Test func anInvitationComesFromALink() throws {
        let key = Data(repeating: 3, count: 32)
        let link = PairingLink(scheme: PairingLink.debugScheme, hostKey: key, token: Self.token, expiresAt: Date(), hostName: "Studio", urls: [Self.a.absoluteString])
        #expect(PairingInvitation(link: link) == PairingInvitation(token: Self.token, hostKey: key))
    }

    @MainActor @Test func invitationErrorsMapToTheirStatuses() {
        #expect(HostConnection.status(for: RemoteInvitationError.expired) == .invitationExpired)
        #expect(HostConnection.status(for: RemoteInvitationError.used) == .invitationUsed)
        #expect(HostConnection.status(for: RemoteInvitationError.invalid) == .invitationInvalid)
        #expect(HostConnection.status(for: RemoteTrustError.pairingDenied) == .pairingDenied)
    }
}
