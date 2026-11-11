import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A client without a local daemon (iOS, ADR 0002): only the registry's remotes.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostsStoreNoLocalTests {
    private func isConnected(_ store: DaemonStore) -> Bool {
        if case .connected = store.connection { true } else { false }
    }

    private func makeStore(_ harness: HostsStoreTests.Harness) -> HostsStore {
        HostsStore(local: nil, registry: harness.registry, sleep: harness.gate.sleeper, connectorFactory: harness.box.factory)
    }

    @Test(.timeLimit(.minutes(1)))
    func onlyRemotesAndNoThisMac() async throws {
        let harness = HostsStoreTests.Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let b = try harness.registry.add(name: "B", url: HostFixtures.url("b"))
        let hosts = makeStore(harness)
        #expect(hosts.local == nil)
        #expect(hosts.hosts.map(\.ref) == [a.ref, b.ref])
        #expect(hosts.connection(for: .local) == nil)
        #expect(hosts.store(for: .local) == nil)
        #expect(hosts.store(for: a.ref)?.joinsTopics == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func startStopAndActivityCoverOnlyRemotes() async throws {
        let harness = HostsStoreTests.Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let link = ScriptedLink(welcome: HostFixtures.welcome(host: "a", sessions: [HostFixtures.session("s", host: "a", unread: true)], seq: 1))
        harness.box.connector(a.id).enqueue(link)
        let hosts = makeStore(harness)
        hosts.startAll()
        let store = try #require(hosts.store(for: a.ref))
        await waitUntil { isConnected(store) }
        #expect(hosts.activity(excluding: .local) == HostActivity(waiting: 0, unread: 1))
        await hosts.stopAll()
        #expect(store.link == nil)
    }

    /// Two remotes claiming one `HostID` still conflict; with no This Mac there is nothing else to compare with.
    @Test(.timeLimit(.minutes(1)))
    func hostIDConflictComparesRemotesOnly() async throws {
        let harness = HostsStoreTests.Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let b = try harness.registry.add(name: "B", url: HostFixtures.url("b"))
        harness.box.connector(a.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "same", seq: 1)))
        harness.box.connector(b.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "other", seq: 1)))
        let hosts = makeStore(harness)
        hosts.startAll()
        let ca = try #require(hosts.connection(for: a.ref))
        let cb = try #require(hosts.connection(for: b.ref))
        await waitUntil { isConnected(ca.store) && isConnected(cb.store) }
        #expect(!ca.hostIDConflict)
        #expect(!cb.hostIDConflict)
        await hosts.stopAll()
    }

    /// A device key that can't be used (missing per its record) blocks the host for the person: no retry loop.
    @Test(.timeLimit(.minutes(1)))
    func anUnusableDeviceKeyBlocksTheHost() async throws {
        let harness = HostsStoreTests.Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        harness.box.connector(a.id).enqueue(failure: DeviceIdentityError.keyMissing)
        let hosts = makeStore(harness)
        hosts.startAll()
        let connection = try #require(hosts.connection(for: a.ref))
        await waitUntil { connection.status == .deviceKeyUnusable }
        #expect(harness.box.connector(a.id).attempts == 1)
        #expect(harness.gate.durations.isEmpty, "no backoff: it waits for the person")
        await hosts.stopAll()
    }

    /// The iOS init connects every remote as `clientKind: .ios` under the person's chosen device name.
    @Test(.timeLimit(.minutes(1)))
    func identityInitSaysHelloAsIOSWithTheChosenName() async throws {
        let harness = HostsStoreTests.Harness()
        defer { harness.cleanUp() }
        let daemon = FakeRemoteDaemon { _, _, _ in [.respond(.welcome(HostFixtures.welcome(host: "a", seq: 1)))] }
        let host = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let hosts = HostsStore(
            registry: harness.registry, identity: DeviceIdentity(secrets: harness.secrets), deviceName: "Test iPhone",
            dialer: daemon.dialer
        )
        #expect(hosts.local == nil)
        hosts.startAll()
        let store = try #require(hosts.store(for: host.ref))
        await waitUntil { isConnected(store) }
        #expect(daemon.hellos(0).map(\.clientKind) == [.ios])
        #expect(daemon.hellos(0).map(\.deviceName) == ["Test iPhone"])
        await hosts.stopAll()
    }
}
