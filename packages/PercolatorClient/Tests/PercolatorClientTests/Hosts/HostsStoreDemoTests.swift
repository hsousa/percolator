import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient
@testable import PercolatorDemo

/// The demo host (#485) in `HostsStore`: beside the registry's hosts, never stored, ended by pairing a real one.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostsStoreDemoTests {
    private let harness = HostsStoreInvitationTests.Harness()

    private func connected(_ host: HostConnection) async {
        await waitUntil { if case .connected = host.store.connection { true } else { false } }
    }

    @Test func demoConnectsAndLeavesTheRegistryAlone() async throws {
        let hosts = HostsStore(registry: harness.registry, identity: .init(secrets: harness.secrets), deviceName: "Phone")
        let demo = hosts.startDemo(connector: DemoConnector(clock: ManualClock()), name: "Demo")
        await connected(demo)
        #expect(demo.isDemo)
        #expect(hosts.hosts.map(\.ref) == [HostsStore.demoRef])
        #expect(hosts.demo === demo)
        #expect(harness.registry.hosts.isEmpty)
        #expect(demo.store.sessions.count == 15)
        #expect(hosts.startDemo(connector: DemoConnector(clock: ManualClock()), name: "Demo") === demo)
        await hosts.stopAll()
    }

    @Test func endingTheDemoRemovesTheHost() async {
        let hosts = HostsStore(registry: harness.registry, identity: .init(secrets: harness.secrets), deviceName: "Phone")
        let demo = hosts.startDemo(connector: DemoConnector(clock: ManualClock()), name: "Demo")
        await connected(demo)
        await hosts.endDemo()
        #expect(hosts.demo == nil)
        #expect(hosts.hosts.isEmpty)
    }

    @Test func pairingARealHostKeepsTheDemoUntilItConnects() async throws {
        let hosts = harness.makeStore()
        let demo = hosts.startDemo(connector: DemoConnector(clock: ManualClock()), name: "Demo")
        await connected(demo)
        let added = try hosts.addHost(link: HostsStoreInvitationTests.link())
        // Confirmed but not paired (it may still be cancelled or unreachable): the demo stays.
        #expect(hosts.demo === demo)
        await hosts.endDemoIfPaired()
        #expect(hosts.demo === demo)
        guard case .remote(let id) = added.ref else { Issue.record("expected a remote host"); return }
        let connector = try #require(harness.box.connectors[id])
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome()))
        await connected(added)
        await hosts.endDemoIfPaired()
        #expect(hosts.demo == nil)
        #expect(hosts.hosts.contains { $0 === added })
        await hosts.stopAll()
    }

    @Test func aCancelledPairingLeavesTheDemoUp() async throws {
        let hosts = harness.makeStore()
        let demo = hosts.startDemo(connector: DemoConnector(clock: ManualClock()), name: "Demo")
        let added = try hosts.addHost(link: HostsStoreInvitationTests.link())
        guard case .remote(let id) = added.ref else { Issue.record("expected a remote host"); return }
        try await hosts.removeHost(id)
        await hosts.endDemoIfPaired()
        #expect(hosts.demo === demo)
        await hosts.stopAll()
    }
}
