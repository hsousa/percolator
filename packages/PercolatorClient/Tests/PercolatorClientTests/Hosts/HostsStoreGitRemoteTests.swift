import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1411: what a remote link resolves over (connected hosts only) and when it may (no host still on its first connect).
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostsStoreGitRemoteTests {
    @Test(.timeLimit(.minutes(1)))
    func onlyConnectedHostsAreSearchedAndAConnectingOneHoldsTheLink() async throws {
        let harness = HostsStoreTests.Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let b = try harness.registry.add(name: "B", url: HostFixtures.url("b"))
        let hosts = HostsStore(local: nil, registry: harness.registry, sleep: harness.gate.sleeper, connectorFactory: harness.box.factory)
        #expect(!hosts.hostsSettled, "both hosts are still on their first connect")
        #expect(hosts.remoteRouteHosts.isEmpty)

        harness.box.connector(a.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a")))
        hosts.startAll()
        let storeA = try #require(hosts.store(for: a.ref))
        await waitUntil { if case .connected = storeA.connection { true } else { false } }
        #expect(hosts.remoteRouteHosts.map(\.host) == [a.ref])
        #expect(hosts.remoteRouteHosts.first?.projects == [HostFixtures.project(host: "a")])
        #expect(!hosts.hostsSettled, "B is still connecting")
        #expect(hosts.store(for: b.ref)?.connection == .connecting)
        await hosts.stopAll()
    }

    /// A host reconnecting (after wake, a lost link) holds the link too: resolving now would miss its projects.
    @Test(.timeLimit(.minutes(1)))
    func aReconnectingHostHoldsTheLinkUntilItSettles() async throws {
        let harness = HostsStoreTests.Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let hosts = HostsStore(local: nil, registry: harness.registry, sleep: harness.gate.sleeper, connectorFactory: harness.box.factory)
        let link = ScriptedLink(welcome: HostFixtures.welcome(host: "a"))
        harness.box.connector(a.id).enqueue(link)
        hosts.startAll()
        let store = try #require(hosts.store(for: a.ref))
        await waitUntil { if case .connected = store.connection { true } else { false } }
        #expect(hosts.hostsSettled)
        harness.box.connector(a.id).enqueue(failure: RemoteTrustError.pairingDenied)
        link.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        #expect(!hosts.hostsSettled)
        #expect(hosts.remoteRouteHosts.isEmpty)
        harness.gate.release()
        await waitUntil { if case .blocked = store.connection { true } else { false } }
        #expect(hosts.hostsSettled, "a blocked host won't come back by itself")
        await hosts.stopAll()
    }

    @Test func noHostsAreSettledAndSearchNothing() throws {
        let harness = HostsStoreTests.Harness()
        defer { harness.cleanUp() }
        let hosts = HostsStore(local: nil, registry: harness.registry, sleep: harness.gate.sleeper, connectorFactory: harness.box.factory)
        #expect(hosts.hostsSettled)
        #expect(hosts.remoteRouteHosts.isEmpty)
    }
}
