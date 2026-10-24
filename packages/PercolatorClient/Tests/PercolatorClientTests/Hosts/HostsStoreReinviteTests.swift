import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A host added from a link, with real `RemoteConnector`s over a `FakeRemoteDaemon`: re-trusting a changed key and
/// re-adding the host from a fresh link.
@MainActor @Suite struct HostsStoreReinviteTests {
    private static let a = URL(string: "ws://192.168.1.5:7777")!
    private static let b = URL(string: "wss://studio.example.com/percolator")!
    nonisolated private static let spent = Data((0..<16).map { UInt8($0 + 1) })
    nonisolated private static let fresh = Data((0..<16).map { UInt8(0xA0 + $0) })

    @MainActor struct Harness {
        let directory = HostFixtures.directory()
        let secrets = InMemorySecretStore()
        let registry: HostRegistry
        let identity: DeviceIdentity
        let gate = SleepGate()

        init() {
            registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
            identity = DeviceIdentity(secrets: secrets)
        }

        func makeStore(_ daemon: FakeRemoteDaemon) -> HostsStore {
            let factory: HostsStore.InvitingConnectorFactory = { [registry, identity] host, invitation, status in
                RemoteConnector(
                    host: host.id, registry: registry, identity: identity, deviceName: "Laptop", clientKind: .test,
                    handshakeTimeout: .seconds(5), dialer: daemon.dialer, invitation: invitation, status: status
                )
            }
            return HostsStore(local: WaitingConnector(), registry: registry, sleep: gate.sleeper, connectorFactory: factory)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: directory) }
    }

    /// Welcomes an ordinary hello and a valid proof of `fresh`; `spent` gets `verdict`.
    private static func host(verdict: ProtocolError.Code = .invitationUsed) -> FakeRemoteDaemon {
        FakeRemoteDaemon { context in
            let welcome = FakeRemoteDaemon.Action.respond(.welcome(FakeRemoteDaemon.welcome()))
            guard let invitation = context.message.invitation else { return [welcome] }
            if invitation.id == InvitationProofs.id(token: fresh),
               InvitationProofs.verify(proof: invitation.proof, token: fresh, handshakeHash: context.handshakeHash) {
                return [welcome]
            }
            let code: ProtocolError.Code = invitation.id == InvitationProofs.id(token: spent) ? verdict : .invitationInvalid
            return [.respond(.failure(ProtocolError(code: code, message: code.rawValue)))]
        }
    }

    private static func link(key: Data, token: Data, urls: [URL], hostName: String? = "Studio") -> PairingLink {
        PairingLink(
            scheme: PairingLink.debugScheme, hostKey: key, token: token, expiresAt: Date(timeIntervalSinceNow: 600),
            hostName: hostName, urls: urls.map(\.absoluteString)
        )
    }

    private static func key(_ daemon: FakeRemoteDaemon) -> Data { daemon.hostKey.publicKey.rawRepresentation }

    private static func isConnected(_ store: DaemonStore) -> Bool {
        if case .connected = store.connection { true } else { false }
    }

    private static func allHellos(_ daemon: FakeRemoteDaemon) -> [Hello] {
        daemon.dials.indices.flatMap { daemon.hellos($0) }
    }

    // MARK: Re-trust

    @Test(.timeLimit(.minutes(1)))
    func retrustingAHostAddedFromALinkDropsTheInvitationAndPairsTheOrdinaryWay() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let daemon = Self.host()
        let hosts = harness.makeStore(daemon)
        // Every route shows the daemon's key, not the link's.
        let linkKey = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        let connection = try hosts.addHost(link: Self.link(key: linkKey, token: Self.fresh, urls: [Self.a, Self.b]))
        guard case .remote(let id) = connection.ref else { throw HostRegistryError.unknownHost }
        // The person typed them (before the first connect reads them): a mismatch on a typed route is a changed key.
        try harness.registry.updateRoutes(id, urls: [Self.a, Self.b])
        let changed = RemoteHostStatus.hostKeyChanged(expected: linkKey.base64EncodedString(), actual: daemon.hostKeyBase64)
        await waitUntil { connection.status == changed }
        #expect(Self.allHellos(daemon).isEmpty, "nothing is sent to another key")

        try await hosts.retrust(id)
        await waitUntil { Self.isConnected(connection.store) }
        #expect(connection.status == .connected)
        #expect(harness.registry.host(id)?.pinnedHostKey == daemon.hostKeyBase64)
        #expect(connection.invitation?.invitation == nil)
        let hellos = Self.allHellos(daemon)
        #expect(hellos.count == 1)
        #expect(hellos.allSatisfy { $0.invitation == nil }, "the token never reaches the re-trusted key")
        await hosts.stopAll()
        await daemon.settle()
    }

    /// Routes from the link are host-origin: another key there means another machine at that address, not a changed
    /// key, so the host keeps retrying (never blocked, nothing to re-trust) and its invitation is kept.
    @Test(.timeLimit(.minutes(1)))
    func aLinkHostWhoseRoutesShowAnotherKeyIsUnreachableNotBlocked() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let daemon = Self.host()
        let hosts = harness.makeStore(daemon)
        let linkKey = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        let connection = try hosts.addHost(link: Self.link(key: linkKey, token: Self.fresh, urls: [Self.a, Self.b]))
        while harness.gate.durations.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(connection.status == .connecting)
        #expect(connection.changedHostKey == nil)
        #expect(connection.store.blockingError == nil)
        #expect(connection.invitation?.invitation != nil, "kept for the next attempt")
        #expect(Self.allHellos(daemon).isEmpty, "nothing is sent to another key")
        await hosts.stopAll()
        await daemon.settle()
    }

    // MARK: Re-adding from a fresh link

    @Test(.timeLimit(.minutes(1)), arguments: [
        (ProtocolError.Code.invitationUsed, RemoteHostStatus.invitationUsed),
        (.invitationExpired, .invitationExpired),
        (.invitationInvalid, .invitationInvalid),
    ])
    func aFreshLinkReinvitesTheSameHost(verdict: ProtocolError.Code, status: RemoteHostStatus) async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let daemon = Self.host(verdict: verdict)
        let hosts = harness.makeStore(daemon)
        let first = try hosts.addHost(link: Self.link(key: Self.key(daemon), token: Self.spent, urls: [Self.a]), name: "Desk")
        guard case .remote(let id) = first.ref else { throw HostRegistryError.unknownHost }
        await waitUntil { first.status == status }

        let again = try hosts.addHost(link: Self.link(key: Self.key(daemon), token: Self.fresh, urls: [Self.b, Self.a], hostName: "Renamed"))
        #expect(again === first)
        #expect(hosts.remotes.count == 1)
        #expect(harness.registry.hosts.map(\.id) == [id])
        await waitUntil { Self.isConnected(again.store) }
        #expect(again.status == .connected)
        #expect(again.name == "Desk", "the existing name is kept")
        let last = try #require(Self.allHellos(daemon).last)
        #expect(last.invitation?.id == InvitationProofs.id(token: Self.fresh))
        #expect(again.invitation?.invitation == nil, "spent by the welcome")
        // The link's routes replace the host-origin ones, in the link's order, and are saved.
        #expect(harness.registry.host(id)?.urls == [Self.b, Self.a])
        let reread = HostRegistry(file: harness.directory.appending(path: "hosts.json"), secrets: harness.secrets)
        #expect(reread.host(id)?.urls == [Self.b, Self.a])
        #expect(reread.host(id)?.pinnedHostKey == daemon.hostKeyBase64)
        await hosts.stopAll()
        await daemon.settle()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLinkWhoseRouteBelongsToAHostWithAnotherKeyIsADuplicate() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let daemon = Self.host()
        let other = try harness.registry.add(name: "Other", urls: [Self.a], pinnedKey: HostFixtures.keyB)
        let unpinned = try harness.registry.add(name: "Unpinned", url: HostFixtures.url("unpinned"))
        let mine = try harness.registry.add(name: "Mine", urls: [Self.b], pinnedKey: daemon.hostKeyBase64)
        let hosts = harness.makeStore(daemon)
        #expect(throws: HostRegistryError.duplicateURL) {
            try hosts.addHost(link: Self.link(key: Data(repeating: 3, count: 32), token: Self.fresh, urls: [Self.a]))
        }
        #expect(throws: HostRegistryError.duplicateURL) {
            try hosts.addHost(link: Self.link(key: Data(repeating: 3, count: 32), token: Self.fresh, urls: [HostFixtures.url("unpinned")]))
        }
        // The key of a registered host, but a route of another host: nothing changes.
        #expect(throws: HostRegistryError.duplicateURL) {
            try hosts.addHost(link: Self.link(key: Self.key(daemon), token: Self.fresh, urls: [Self.b, Self.a]))
        }
        #expect(hosts.remotes.map(\.ref) == [other.ref, unpinned.ref, mine.ref])
        #expect(harness.registry.hosts.map(\.id) == [other.id, unpinned.id, mine.id])
        #expect(harness.registry.host(mine.id)?.urls == [Self.b])
        #expect(hosts.connection(for: mine.ref)?.invitation == nil)
        #expect(daemon.dials.isEmpty)
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func discardingAReinvitesInvitationDropsItsToken() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let known = try harness.registry.add(name: "Studio", urls: [Self.a], pinnedKey: HostFixtures.keyB)
        let factory: HostsStore.InvitingConnectorFactory = { _, _, _ in WaitingConnector() }
        let hosts = HostsStore(local: WaitingConnector(), registry: harness.registry, sleep: harness.gate.sleeper, connectorFactory: factory)
        let key = try #require(Data(base64Encoded: HostFixtures.keyB))
        let connection = try hosts.addHost(link: Self.link(key: key, token: Self.fresh, urls: [Self.a]))
        #expect(connection.ref == known.ref)
        await connection.idle()
        let box = try #require(connection.invitation)
        #expect(box.invitation != nil)

        connection.discardInvitation()
        #expect(box.invitation == nil, "a connector holding it connects as if it had none")
        #expect(hosts.remotes.map(\.ref) == [known.ref], "the host stays")
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func reinvitingAHostWithTypedRoutesAdvertisesOnlyTheLinksNewOnes() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let known = try harness.registry.add(name: "Studio", urls: [Self.a], pinnedKey: HostFixtures.keyB)
        let factory: HostsStore.InvitingConnectorFactory = { _, _, _ in WaitingConnector() }
        let hosts = HostsStore(local: WaitingConnector(), registry: harness.registry, sleep: harness.gate.sleeper, connectorFactory: factory)
        let key = try #require(Data(base64Encoded: HostFixtures.keyB))
        _ = try hosts.addHost(link: Self.link(key: key, token: Self.fresh, urls: [Self.a, Self.b]))
        let host = try #require(harness.registry.host(known.id))
        #expect(host.urls == [Self.a, Self.b])
        #expect(host.advertisedURLs == [Self.b], "the typed route stays out")
        await hosts.stopAll()
    }
}
