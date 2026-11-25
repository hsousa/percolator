import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

// Issue #178: a remote connection's welcome carries the host's current addresses (never loopback).

@Suite(.timeLimit(.minutes(1))) struct AdvertisedRoutesTests {
    private func welcome(_ f: RemoteFixture) async throws -> Welcome {
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        let response = try await peer.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        guard case .welcome(let welcome) = response else { throw PeerError.unexpected(String(describing: response)) }
        return welcome
    }

    @Test func remoteWelcomeCarriesTheListenersRoutes() async throws {
        let listening = ["127.0.0.1:7777", "192.168.1.5:7777"]
        let f = try await RemoteFixture(listening: listening)
        let routes = try await welcome(f).routes
        #expect(routes == InvitationURLs.build(listening: listening, includeLoopback: false))
        #expect(routes == ["ws://192.168.1.5:7777"])
        await f.finish()
    }

    @Test func loopbackOnlyListenerGivesNoRoutes() async throws {
        let f = try await RemoteFixture(listening: ["127.0.0.1:7777"])
        #expect(try await welcome(f).routes == nil)
        await f.finish()
    }

    @Test func wildcardBindUsesTheInterfaceAddressesOfItsFamily() async throws {
        let f = try await RemoteFixture(listening: ["0.0.0.0:7777"], listInterfaces: RemoteFixture.lan("192.168.1.5", "fd00::2"))
        #expect(try await welcome(f).routes == ["ws://192.168.1.5:7777"])
        await f.finish()
    }

    @Test func localWelcomeHasNoRoutes() async throws {
        let f = try await RemoteFixture(listening: ["192.168.1.5:7777"])
        let (client, served) = LoopbackTransport.pair()
        f.server.adopt(served)
        let peer = Peer(client)
        let response = try await peer.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        guard case .welcome(let welcome) = response else { throw PeerError.unexpected(String(describing: response)) }
        #expect(welcome.routes == nil)
        await f.finish()
    }

    /// While a configure that moves the addresses waits for the listener, `listening` is stale: nothing is advertised.
    @Test func noRoutesWhileTheAddressesAreMoving() async throws {
        let f = try await RemoteFixture(listening: ["192.168.1.5:7777"])
        #expect(await f.remote.advertisedRoutes() == ["ws://192.168.1.5:7777"])
        let gate = Gate()
        f.remote.onReconfigure { _ in await gate.wait() }
        let moving = Task { await f.configure(RemoteConfigureParams(port: 8888)) }
        #expect(await pollUntil { gate.entered == 1 })
        #expect(await f.remote.advertisedRoutes() == nil)
        gate.open()
        _ = await moving.value
        await f.finish()
    }

    /// A hello that lands mid-configure is welcomed without routes; once the configure is done the next hello gets them.
    @Test func helloWhileTheAddressesAreMovingGetsNoRoutes() async throws {
        let f = try await RemoteFixture(listening: ["192.168.1.5:7777"])
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let gate = Gate()
        f.remote.onReconfigure { _ in await gate.wait() }
        let moving = Task { await f.configure(RemoteConfigureParams(port: 8888)) }
        #expect(await pollUntil { gate.entered == 1 })
        let (during, _, _) = try await f.remoteClient(key: key)
        let first = try await during.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        guard case .welcome(let duringWelcome) = first else { throw PeerError.unexpected(String(describing: first)) }
        #expect(duringWelcome.routes == nil)
        gate.open()
        _ = await moving.value
        await f.remote.recordListener(listening: ["192.168.1.5:8888"], failure: nil, sequence: 2)
        let (after, _, _) = try await f.remoteClient(key: key, source: "10.0.0.2")
        let second = try await after.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .test)))
        guard case .welcome(let afterWelcome) = second else { throw PeerError.unexpected(String(describing: second)) }
        #expect(afterWelcome.routes == ["ws://192.168.1.5:8888"])
        await f.finish()
    }

    /// The welcome of a device paired by invitation is a normal one: it carries the host's routes.
    @Test func invitationPairedFirstWelcomeCarriesRoutes() async throws {
        let f = try await RemoteFixture(listening: ["192.168.1.5:7777"])
        let (_, link) = try await f.invite()
        let (peer, secure, _) = try await f.remoteClient(invitation: link.token)
        let hash = try #require(secure.handshakeHash)
        let proof = InvitationProof(id: InvitationProofs.id(token: link.token), proof: InvitationProofs.proof(token: link.token, handshakeHash: hash))
        let hello = Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios, deviceName: "Phone", invitation: proof)
        let response = try await peer.request(.hello(hello))
        guard case .welcome(let welcome) = response else { throw PeerError.unexpected(String(describing: response)) }
        #expect(welcome.routes == ["ws://192.168.1.5:7777"])
        await f.finish()
    }
    /// A device paired by code (approved on the host) says hello again on the same connection: that welcome carries
    /// the routes too.
    @Test func codePairedReHelloWelcomeCarriesRoutes() async throws {
        let f = try await RemoteFixture(listening: ["192.168.1.5:7777"])
        let local = try await f.local()
        let (peer, _, _) = try await f.remoteClient()
        let hello = Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios, transport: "remote", deviceName: "iPad")
        let first = try await peer.request(.hello(hello))
        guard case .pairing(let info) = first else { throw PeerError.unexpected(String(describing: first)) }
        #expect(try await local.event() == .pairingRequested(info))
        #expect(try await local.request(.pairingApprove(id: info.id)) == .pairing(info))
        #expect(try await peer.event() == .pairingResult(PairingResult(id: info.id, outcome: .approved)))
        let second = try await peer.request(.hello(hello))
        guard case .welcome(let welcome) = second else { throw PeerError.unexpected(String(describing: second)) }
        #expect(welcome.routes == ["ws://192.168.1.5:7777"])
        await f.finish()
    }
}
