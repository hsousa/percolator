import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Lifecycle operations that overlap: a store's stop is held (its link's `close()` waits on a `Hold`) while another
/// operation comes in, then released.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostsStoreRaceTests {
    typealias Harness = HostsStoreTests.Harness

    private func isConnected(_ store: DaemonStore) -> Bool {
        if case .connected = store.connection { true } else { false }
    }

    private func isBlocked(_ store: DaemonStore) -> Bool {
        if case .blocked = store.connection { true } else { false }
    }

    /// A host connected over a link whose close is held.
    private func connectedHost(_ harness: Harness, hold: Hold) async throws -> (HostsStore, HostConnection, RemoteHost) {
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        harness.box.connector(a.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1), closeHold: hold))
        let hosts = harness.makeStore()
        hosts.startAll()
        let connection = try #require(hosts.connection(for: a.ref))
        await waitUntil { isConnected(connection.store) }
        return (hosts, connection, a)
    }

    @Test(.timeLimit(.minutes(1)))
    func overlappingURLChangesEndOnTheLatestURLWithOneLiveStore() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hold = Hold()
        let (hosts, connection, a) = try await connectedHost(harness, hold: hold)
        let original = connection.store
        harness.box.renew(a.id)
        harness.box.connector(a.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 5)))

        let first = Task { try await hosts.updateHost(a.id, url: HostFixtures.url("b")) }
        await hold.arrived()
        let second = Task { try await hosts.updateHost(a.id, url: HostFixtures.url("c")) }
        await waitUntil { connection.remote?.url == HostFixtures.url("c") }
        hold.release()
        try await first.value
        try await second.value

        #expect(harness.registry.host(a.id)?.url == HostFixtures.url("c"))
        #expect(harness.box.urls[a.id] == HostFixtures.url("c"))
        // The superseded change made no connector of its own.
        #expect(harness.box.made[a.id] == 2)
        #expect(connection.store !== original)
        #expect(!original.isRunning)
        #expect(original.link == nil)
        #expect(connection.store.isRunning)
        await waitUntil { connection.store.lastSeq == 5 }
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func aHostRemovedWhileReconnectingStaysStopped() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hold = Hold()
        let (hosts, connection, a) = try await connectedHost(harness, hold: hold)
        let store = connection.store
        // Would be picked up if the store ran again.
        harness.box.connector(a.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 9)))

        let reconnecting = connection.reconnect()
        await hold.arrived()
        let removing = Task { try await hosts.removeHost(a.id) }
        await waitUntil { hosts.connection(for: a.ref) == nil }
        hold.release()
        await reconnecting.value
        try await removing.value

        #expect(!store.isRunning)
        #expect(store.loopsStarted == 1)
        #expect(store.link == nil)
        #expect(harness.box.connector(a.id).attempts == 1)
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func aReconnectDuringAURLChangeLeavesOnlyTheNewStoreRunning() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hold = Hold()
        let (hosts, connection, a) = try await connectedHost(harness, hold: hold)
        let original = connection.store
        harness.box.renew(a.id)
        let moved = harness.box.connector(a.id)
        moved.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 5)))
        moved.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 6)))

        let moving = Task { try await hosts.updateHost(a.id, url: HostFixtures.url("b")) }
        await hold.arrived()
        let reconnecting = connection.reconnect()
        hold.release()
        try await moving.value
        await reconnecting.value

        #expect(!original.isRunning)
        #expect(original.loopsStarted == 1)
        #expect(original.link == nil)
        #expect(connection.store !== original)
        #expect(connection.store.isRunning)
        #expect(harness.box.urls[a.id] == HostFixtures.url("b"))
        await waitUntil { isConnected(connection.store) }
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func startAllDuringASuspendedStopAllEndsStarted() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hold = Hold()
        let (hosts, connection, a) = try await connectedHost(harness, hold: hold)
        let store = connection.store
        harness.box.connector(a.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 3)))

        let stopping = Task { await hosts.stopAll() }
        await hold.arrived()
        hosts.startAll()
        hold.release()
        await stopping.value
        await connection.idle()
        await hosts.local!.idle()

        #expect(store.isRunning)
        #expect(hosts.local!.store.isRunning)
        await waitUntil { store.lastSeq == 3 }
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLateReportFromAReplacedConnectorIsIgnored() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let hosts = harness.makeStore()
        hosts.startAll()
        let connection = try #require(hosts.connection(for: a.ref))
        let oldSink = try #require(harness.box.statusSinks[a.id])
        harness.box.renew(a.id)
        try await hosts.updateHost(a.id, url: HostFixtures.url("b"))

        let info = PairingInfo(id: "p1", code: "123456", expiresAt: Date(timeIntervalSinceNow: 60))
        harness.box.report(.awaitingPairing(info), for: a.id)
        await waitUntil { connection.status == .awaitingPairing(info) }
        let handled = connection.handledReports
        oldSink(.pairingDenied)
        await waitUntil { connection.handledReports == handled + 1 }
        #expect(connection.status == .awaitingPairing(info))
        await hosts.stopAll()
    }

    private struct OtherRefusal: PermanentConnectError {}

    @Test(.timeLimit(.minutes(1)))
    func aBlockedHostsStatusComesFromItsError() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let b = try harness.registry.add(name: "B", url: HostFixtures.url("b"))
        let c = try harness.registry.add(name: "C", url: HostFixtures.url("c"))
        harness.box.connector(a.id).enqueue(failure: RemoteTrustError.hostKeyMismatch(expected: HostFixtures.keyA, actual: HostFixtures.keyB))
        harness.box.connector(b.id).enqueue(failure: RemoteTrustError.pairingDenied)
        harness.box.connector(c.id).enqueue(failure: OtherRefusal())
        let hosts = harness.makeStore()
        let ca = try #require(hosts.connection(for: a.ref))
        let cb = try #require(hosts.connection(for: b.ref))
        let cc = try #require(hosts.connection(for: c.ref))
        // A stale report doesn't outrank the store's own reason.
        harness.box.report(.awaitingPairing(PairingInfo(id: "p", code: "1", expiresAt: .distantFuture)), for: b.id)
        await waitUntil { cb.handledReports == 1 }
        hosts.startAll()
        await waitUntil { isBlocked(ca.store) && isBlocked(cb.store) && isBlocked(cc.store) }
        #expect(ca.status == .hostKeyChanged(expected: HostFixtures.keyA, actual: HostFixtures.keyB))
        #expect(ca.changedHostKey == HostFixtures.keyB)
        #expect(cb.status == .pairingDenied)
        #expect(cb.changedHostKey == nil)
        #expect(cc.status == .notAuthorized)
        #expect(HostConnection.status(for: RemoteTrustError.pairingExpired) == .pairingExpired)
        await hosts.stopAll()
    }

    /// This Mac blocked by a socket path too long to dial reads as connecting (the banner gives the reason), never as a
    /// remote's refusal; a remote blocked by a trust error still reads its error.
    @Test(.timeLimit(.minutes(1)))
    func thisMacBlockedBySocketPathReadsConnectingNotNotAuthorized() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        harness.box.connector(a.id).enqueue(failure: RemoteTrustError.pairingDenied)
        let local = ScriptedConnector()
        local.enqueue(failure: SocketPathTooLongError(path: "/x", bytes: 104, limit: 103))
        let hosts = HostsStore(local: local, registry: harness.registry, sleep: harness.gate.sleeper, connectorFactory: harness.box.factory)
        let ca = try #require(hosts.connection(for: a.ref))
        hosts.startAll()
        await waitUntil { isBlocked(hosts.local!.store) && isBlocked(ca.store) }
        #expect(hosts.local!.store.blockingError is SocketPathTooLongError)
        #expect(hosts.local!.status == .connecting)
        #expect(ca.status == .pairingDenied)
        await hosts.stopAll()
    }
}
