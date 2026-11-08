import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Routes a host advertises change the registry behind its `HostConnection`: the connection shows them at once, and an
/// edit that leaves the URL alone never writes a stale one back.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostsStoreAdvertisedTests {
    private static let typed = URL(string: "wss://studio.example.com/percolator")!
    nonisolated private static let reported = URL(string: "ws://10.0.0.2:7000")!

    @MainActor struct Harness {
        let directory = HostFixtures.directory()
        let secrets = InMemorySecretStore()
        let registry: HostRegistry
        let box = ConnectorBox()
        let gate = SleepGate()

        init() { registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets) }

        func makeStore() -> HostsStore {
            HostsStore(local: WaitingConnector(), registry: registry, sleep: gate.sleeper, connectorFactory: box.factory)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: directory) }
    }

    @Test(.timeLimit(.minutes(1)))
    func anAdvertisementShowsOnTheConnectionAtOnce() throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hosts = harness.makeStore()
        let connection = try hosts.addHost(name: "Studio", url: Self.typed)
        let id = try #require(connection.remote?.id)
        try harness.registry.applyAdvertised(id, urls: [Self.reported], carrying: nil)
        #expect(connection.remote?.urls == [Self.typed, Self.reported])
        #expect(connection.remote?.advertisedURLs == [Self.reported])
    }

    @Test(.timeLimit(.minutes(1)))
    func aWelcomesRoutesReachTheConnection() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.welcome(FakeRemoteDaemon.welcome(routes: [Self.reported.absoluteString])))] }
        let factory: HostsStore.ConnectorFactory = { [registry = harness.registry, secrets = harness.secrets] host, status in
            RemoteConnector(
                host: host.id, registry: registry, identity: DeviceIdentity(secrets: secrets), deviceName: "Laptop", clientKind: .test,
                dialer: daemon.dialer, status: status
            )
        }
        let hosts = HostsStore(local: WaitingConnector(), registry: harness.registry, sleep: harness.gate.sleeper, connectorFactory: factory)
        let connection = try hosts.addHost(name: "Studio", url: Self.typed)
        await waitUntil { connection.remote?.urls.count == 2 }
        #expect(connection.remote?.urls == [Self.typed, Self.reported])
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnchangedURLIsNotAMove() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hosts = harness.makeStore()
        let connection = try hosts.addHost(name: "Studio", url: Self.typed)
        let id = try #require(connection.remote?.id)
        try harness.registry.applyAdvertised(id, urls: [Self.reported], carrying: nil)
        try await hosts.updateHost(id, name: "Studio Mac", url: Self.typed)
        #expect(harness.box.made[id] == 1)
        #expect(harness.registry.host(id)?.urls == [Self.typed, Self.reported])
        #expect(harness.registry.host(id)?.advertisedURLs == [Self.reported])
        #expect(connection.name == "Studio Mac")
    }

    /// A host added from a link whose first route the host replaced: the connection shows the new first route, so an
    /// edit starting from it changes nothing about the routes.
    @Test(.timeLimit(.minutes(1)))
    func aReplacedFirstRouteIsWhatTheConnectionShows() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let id = try harness.registry.add(name: "Studio", urls: [Self.typed], hostOrigin: true).id
        let hosts = harness.makeStore()
        let connection = try #require(hosts.connection(for: .remote(id)))
        try harness.registry.applyAdvertised(id, urls: [Self.reported], carrying: nil)
        #expect(connection.remote?.url == Self.reported)
        try await hosts.updateHost(id, url: connection.remote?.url)
        #expect(harness.box.made[id] == 1)
        #expect(harness.registry.host(id)?.urls == [Self.reported, Self.typed])
    }
}
