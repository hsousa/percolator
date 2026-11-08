import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `HostsStore.addHost(link:)`: a host added from an invitation link.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostsStoreInvitationTests {
    @MainActor struct Harness {
        let directory: URL
        let secrets: InMemorySecretStore
        let registry: HostRegistry
        let local = WaitingConnector()
        let box = ConnectorBox()
        let gate = SleepGate()

        var file: URL { directory.appending(path: "hosts.json") }

        init(directory: URL = HostFixtures.directory(), secrets: InMemorySecretStore = InMemorySecretStore()) {
            self.directory = directory
            self.secrets = secrets
            registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
        }

        func makeStore() -> HostsStore {
            HostsStore(local: local, registry: registry, sleep: gate.sleeper, connectorFactory: box.invitingFactory)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: directory) }
    }

    static let token = Data((0..<16).map { UInt8(0xF0 - $0) })
    static let hostKey = Data(repeating: 7, count: 32)

    static func link(_ urls: [String] = ["wss://studio.example.com/percolator", "ws://192.168.1.20:7420/"], hostName: String? = "Studio", key: Data = hostKey) -> PairingLink {
        PairingLink(
            scheme: PairingLink.debugScheme, hostKey: key, token: token, expiresAt: Date(timeIntervalSinceNow: 600),
            hostName: hostName, urls: urls
        )
    }

    private func id(_ connection: HostConnection) throws -> String {
        guard case .remote(let id) = connection.ref else { throw HostRegistryError.unknownHost }
        return id
    }

    private func isBlocked(_ store: DaemonStore) -> Bool {
        if case .blocked = store.connection { true } else { false }
    }

    private func isConnected(_ store: DaemonStore) -> Bool {
        if case .connected = store.connection { true } else { false }
    }

    @Test(.timeLimit(.minutes(1)))
    func addingFromALinkPinsTheKeyAndEveryRouteBeforeConnecting() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hosts = harness.makeStore()
        let link = Self.link()
        let connection = try hosts.addHost(link: link)
        let id = try id(connection)
        let urls = link.urls.map { URL(string: $0)! }
        #expect(connection.name == "Studio")
        #expect(hosts.hosts.map(\.ref) == [.local, connection.ref])
        // The connector was made from an entry already holding the key and the routes, saved before any connect.
        let made = try #require(harness.box.hosts[id]?.first)
        #expect(made.pinnedHostKey == HostFixtures.keyA)
        #expect(made.urls == urls)
        let reread = HostRegistry(file: harness.file, secrets: harness.secrets)
        #expect(reread.host(id)?.pinnedHostKey == HostFixtures.keyA)
        #expect(reread.host(id)?.urls == urls)
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func linkRoutesAreHostOriginForANewHostAndAReinvite() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hosts = harness.makeStore()
        let connection = try hosts.addHost(link: Self.link(["wss://a.example.com/p"]))
        let id = try id(connection)
        #expect(harness.registry.host(id)?.advertisedURLs == [URL(string: "wss://a.example.com/p")!])
        _ = try hosts.addHost(link: Self.link(["wss://b.example.com/p"]))
        #expect(harness.registry.host(id)?.urls.count == 2)
        #expect(harness.registry.host(id)?.advertisedURLs == harness.registry.host(id)?.urls)
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func theNameDefaultsToTheLinksHostNameThenTheFirstRoutesHost() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hosts = harness.makeStore()
        let unnamed = try hosts.addHost(link: Self.link(["wss://mini.example.com/p"], hostName: nil))
        #expect(unnamed.name == "mini.example.com")
        let renamed = try hosts.addHost(link: Self.link(["wss://other.example.com/p"], key: Data(repeating: 8, count: 32)), name: "Desk")
        #expect(renamed.name == "Desk")
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func theTokenReachesTheFirstConnectorAndIsGoneAfterAWelcome() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hosts = harness.makeStore()
        let link = Self.link()
        let connection = try hosts.addHost(link: link)
        let id = try id(connection)
        let given = try #require(harness.box.invitations[id]?.first ?? nil)
        #expect(given.invitation == PairingInvitation(link: link))
        #expect(connection.invitation === given)

        harness.box.connector(id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "studio")))
        harness.box.report(.connected, for: id)
        await waitUntil { connection.handledReports >= 1 }
        await waitUntil { connection.status == .connected }
        #expect(given.invitation == nil)
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [
        (RemoteInvitationError.expired, RemoteHostStatus.invitationExpired),
        (.used, .invitationUsed),
        (.invalid, .invitationInvalid),
    ])
    func aPermanentInvitationErrorBlocksWithItsStatusAndNoReconnectLoop(error: RemoteInvitationError, status: RemoteHostStatus) async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hosts = harness.makeStore()
        let connection = try hosts.addHost(link: Self.link())
        let id = try id(connection)
        let given = try #require(harness.box.invitations[id]?.first ?? nil)
        let connector = harness.box.connector(id)
        harness.box.report(status, for: id)
        connector.enqueue(failure: error)
        await waitUntil { isBlocked(connection.store) }
        await waitUntil { connection.handledReports >= 1 }
        #expect(connection.status == status)
        #expect(!connection.store.isRunning)
        #expect(harness.gate.durations.isEmpty)
        #expect(connector.attempts == 1)
        #expect(given.invitation == nil)
        #expect(harness.box.made[id] == 1)
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRestartHasNoTokenAndConnectsTheOrdinaryWay() async throws {
        let directory = HostFixtures.directory()
        let secrets = InMemorySecretStore()
        let first = Harness(directory: directory, secrets: secrets)
        defer { first.cleanUp() }
        let hosts = first.makeStore()
        let added = try hosts.addHost(link: Self.link())
        let id = try id(added)
        await hosts.stopAll()

        let second = Harness(directory: directory, secrets: secrets)
        second.box.connector(id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "studio")))
        let relaunched = second.makeStore()
        let connection = try #require(relaunched.connection(for: added.ref))
        #expect(connection.invitation == nil)
        #expect(connection.remote?.pinnedHostKey == HostFixtures.keyA)
        relaunched.startAll()
        await waitUntil { isConnected(connection.store) }
        let given = try #require(second.box.invitations[id])
        #expect(given.count == 1)
        #expect(given.allSatisfy { $0 == nil })
        await relaunched.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func theTokenIsNeverWrittenDown() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hosts = harness.makeStore()
        let connection = try hosts.addHost(link: Self.link())
        let id = try id(connection)
        harness.box.connector(id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "studio")))
        await waitUntil { isConnected(connection.store) }
        await hosts.stopAll()

        let bytes = try Data(contentsOf: harness.file)
        let text = try #require(String(data: bytes, encoding: .utf8))
        #expect(text.contains(HostFixtures.keyA))
        let hex = Self.token.map { String(format: "%02x", $0) }.joined()
        for form in [Self.token.base64URL, Self.token.base64EncodedString(), hex] {
            #expect(!text.contains(form))
        }
        #expect(bytes.range(of: Self.token) == nil)
        #expect(harness.secrets.accounts.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedRegistrationLeavesNothingBehind() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let existing = try harness.registry.add(name: "Old", url: try #require(URL(string: "ws://192.168.1.20:7420/")))
        let before = try Data(contentsOf: harness.file)
        let hosts = harness.makeStore()

        #expect(throws: HostRegistryError.duplicateURL) { try hosts.addHost(link: Self.link()) }
        #expect(throws: HostRegistryError.invalidName) { try hosts.addHost(link: Self.link(["wss://new.example.com/p"]), name: " ") }
        #expect(hosts.remotes.map(\.ref) == [existing.ref])
        #expect(harness.registry.hosts.map(\.id) == [existing.id])
        #expect(try Data(contentsOf: harness.file) == before)
        // Only the existing host's connector was ever made (with no invitation).
        #expect(Array(harness.box.invitations.keys) == [existing.id])
        #expect(harness.box.invitations[existing.id]?.count == 1)
        #expect(harness.secrets.accounts.isEmpty)
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func aReplacementConnectorHasNoInvitation() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hosts = harness.makeStore()
        let connection = try hosts.addHost(link: Self.link())
        let id = try id(connection)
        let given = try #require(harness.box.invitations[id]?.first ?? nil)

        harness.box.renew(id)
        harness.box.connector(id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "studio")))
        try await hosts.updateHost(id, url: HostFixtures.url("moved"))
        #expect(harness.box.made[id] == 2)
        let invitations = try #require(harness.box.invitations[id])
        #expect(invitations.count == 2)
        #expect(invitations.last.flatMap { $0 } == nil)
        #expect(given.invitation == nil)
        await waitUntil { isConnected(connection.store) }
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func removingTheHostDropsTheToken() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hosts = harness.makeStore()
        let connection = try hosts.addHost(link: Self.link())
        let given = try #require(connection.invitation)
        try await hosts.removeHost(try id(connection))
        #expect(given.invitation == nil)
    }
}
