import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct HostsStoreTests {
    /// A registry in a fresh directory, a local connector, the remote connectors by host id, and the store over them.
    @MainActor struct Harness {
        let directory: URL
        let secrets: any SecretStore
        let registry: HostRegistry
        let local = WaitingConnector()
        let box = ConnectorBox()
        let gate = SleepGate()

        init(directory: URL = HostFixtures.directory(), secrets: any SecretStore = InMemorySecretStore()) {
            self.directory = directory
            self.secrets = secrets
            registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
        }

        func makeStore(onLocalVersionMismatch: (@Sendable (MismatchInfo) async -> Bool)? = nil) -> HostsStore {
            HostsStore(
                local: local, onLocalVersionMismatch: onLocalVersionMismatch, registry: registry, sleep: gate.sleeper,
                connectorFactory: box.factory
            )
        }

        func cleanUp() { try? FileManager.default.removeItem(at: directory) }
    }

    private func isConnected(_ store: DaemonStore) -> Bool {
        if case .connected = store.connection { true } else { false }
    }

    @Test(.timeLimit(.minutes(1)))
    func hostsAreThisMacFirstThenTheRegistryOrder() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let b = try harness.registry.add(name: "B", url: HostFixtures.url("b"))
        let hosts = harness.makeStore()
        #expect(hosts.hosts.map(\.ref) == [.local, a.ref, b.ref])
        #expect(hosts.hosts.map(\.name) == [String(localized: "This Mac"), "A", "B"])
        #expect(hosts.local!.remote == nil)
        #expect(hosts.connection(for: a.ref)?.remote == a)
        #expect(hosts.store(for: b.ref) === hosts.connection(for: b.ref)?.store)
        #expect(hosts.store(for: .local) === hosts.local!.store)
        #expect(hosts.connection(for: .remote("h-00000000")) == nil)
        #expect(harness.box.urls[a.id] == a.url)
    }

    /// This Mac's daemon gates no stream on a topic: its store sends no `sub`/`unsub` (#226). A remote's does.
    @Test(.timeLimit(.minutes(1)))
    func onlyRemoteStoresJoinSessionTopics() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let hosts = harness.makeStore()
        #expect(hosts.local!.store.joinsTopics == false)
        #expect(hosts.store(for: a.ref)?.joinsTopics == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func eventsAndFailuresOnOneHostNeverTouchAnother() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let b = try harness.registry.add(name: "B", url: HostFixtures.url("b"))
        let linkA = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1))
        let linkB = ScriptedLink(welcome: HostFixtures.welcome(host: "b", sessions: [HostFixtures.session("one", host: "b")], seq: 1))
        harness.box.connector(a.id).enqueue(linkA)
        harness.box.connector(b.id).enqueue(linkB)
        let hosts = harness.makeStore()
        hosts.startAll()
        let storeA = try #require(hosts.store(for: a.ref))
        let storeB = try #require(hosts.store(for: b.ref))
        await waitUntil { isConnected(storeA) && isConnected(storeB) }
        // The local daemon never answers: it doesn't hold the others back.
        #expect(hosts.local!.store.connection == .connecting)

        linkA.emit(2, .sessionUpserted(HostFixtures.session("new", host: "a")))
        await waitUntil { storeA.lastSeq == 2 }
        #expect(storeA.sessions.map(\.name) == ["new"])
        #expect(storeB.sessions.map(\.name) == ["one"])
        #expect(storeB.lastSeq == 1)

        // A loses its daemon and is then refused for good: B stays connected with its state.
        harness.box.connector(a.id).enqueue(failure: RemoteTrustError.pairingDenied)
        linkA.drop()
        await waitUntil { storeA.connection == .reconnecting(attempt: 1) }
        harness.gate.release()
        await waitUntil { if case .blocked = storeA.connection { true } else { false } }
        #expect(storeB.connection == .connected(daemonVersion: "test-b"))
        #expect(storeB.sessions.map(\.name) == ["one"])
        #expect(!linkB.closed)
        #expect(harness.box.connector(b.id).attempts == 1)
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func addingAHostRegistersAndConnectsIt() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let hosts = harness.makeStore()
        let connection = try hosts.addHost(name: " Studio ", url: HostFixtures.url("studio"), headers: ["CF-Access-Client-Id": "abc"])
        guard case .remote(let id) = connection.ref else { Issue.record("not remote"); return }
        #expect(connection.name == "Studio")
        #expect(hosts.hosts.map(\.ref) == [.local, connection.ref])
        #expect(harness.registry.host(id)?.hasHeaderSecrets == true)
        // Started without a startAll: connecting right away.
        harness.box.connector(id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "studio")))
        await waitUntil { isConnected(connection.store) }
        #expect(connection.status == .connected)
        #expect(harness.box.connector(id).attempts == 1)
        // A bad URL adds nothing.
        #expect(throws: HostRegistryError.invalidURL) { try hosts.addHost(name: "x", url: URL(string: "https://x.example.com")!) }
        #expect(hosts.hosts.count == 2)
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func removingAHostStopsItAndForgetsItsSecretsAndLaterEventsChangeNothing() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let secrets = harness.secrets as! InMemorySecretStore
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"), headers: ["X-Token": "t"])
        let b = try harness.registry.add(name: "B", url: HostFixtures.url("b"))
        let linkA = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1))
        let linkB = ScriptedLink(welcome: HostFixtures.welcome(host: "b", seq: 1))
        harness.box.connector(a.id).enqueue(linkA)
        harness.box.connector(b.id).enqueue(linkB)
        let hosts = harness.makeStore()
        hosts.startAll()
        let removed = try #require(hosts.connection(for: a.ref))
        let storeB = try #require(hosts.store(for: b.ref))
        await waitUntil { isConnected(removed.store) && isConnected(storeB) }
        #expect(secrets.accounts == ["headers.\(a.id)"])
        let events = removed.store.notificationEvents

        try await hosts.removeHost(a.id)
        // Its notification stream ended with it: the app's consumer for this host returns.
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
        #expect(hosts.hosts.map(\.ref) == [.local, b.ref])
        #expect(hosts.connection(for: a.ref) == nil)
        #expect(linkA.closed)
        #expect(removed.store.link == nil)
        #expect(harness.registry.host(a.id) == nil)
        #expect(secrets.accounts.isEmpty)
        // Gone from disk too: a new registry over the same file doesn't bring it back.
        #expect(HostRegistry(file: harness.directory.appending(path: "hosts.json"), secrets: secrets).hosts.map(\.id) == [b.id])

        // Nothing consumes the removed host's link any more, so its speaking up changes nothing, anywhere.
        #expect(!removed.store.isRunning)
        linkA.emit(2, .sessionUpserted(HostFixtures.session("late", host: "a")))
        #expect(removed.store.sessions.isEmpty)
        #expect(removed.store.lastSeq == 1)
        #expect(storeB.sessions.isEmpty)
        #expect(!linkB.closed)
        // Not reconnecting either.
        #expect(harness.box.connector(a.id).attempts == 1)

        await #expect(throws: HostRegistryError.unknownHost) { try await hosts.removeHost(a.id) }
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func aHostWhoseSecretsCantBeDeletedIsStillRemovedAndStopped() async throws {
        let harness = Harness(secrets: FailingDeleteSecretStore())
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let link = ScriptedLink(welcome: HostFixtures.welcome(host: "a"))
        harness.box.connector(a.id).enqueue(link)
        let hosts = harness.makeStore()
        hosts.startAll()
        let connection = try #require(hosts.connection(for: a.ref))
        await waitUntil { isConnected(connection.store) }
        await #expect(throws: FailingDeleteSecretStore.Failure.self) { try await hosts.removeHost(a.id) }
        #expect(hosts.connection(for: a.ref) == nil)
        #expect(harness.registry.host(a.id) == nil)
        #expect(link.closed)
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func retrustingAChangedHostKeyPinsItAndReconnects() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        try harness.registry.pin(a.id, key: HostFixtures.keyA)
        let connector = harness.box.connector(a.id)
        connector.enqueue(failure: RemoteTrustError.hostKeyMismatch(expected: HostFixtures.keyA, actual: HostFixtures.keyB))
        let hosts = harness.makeStore()
        let connection = try #require(hosts.connection(for: a.ref))
        // Nothing to re-trust before a mismatch.
        await #expect(throws: HostsStoreError.noChangedHostKey) { try await hosts.retrust(a.id) }
        hosts.startAll()
        harness.box.report(.connecting, for: a.id)
        harness.box.report(.hostKeyChanged(expected: HostFixtures.keyA, actual: HostFixtures.keyB), for: a.id)
        await waitUntil { connection.status == .hostKeyChanged(expected: HostFixtures.keyA, actual: HostFixtures.keyB) }
        await waitUntil { if case .blocked = connection.store.connection { true } else { false } }
        #expect(connection.changedHostKey == HostFixtures.keyB)
        #expect(connector.attempts == 1)

        connector.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a")))
        try await hosts.retrust(a.id)
        #expect(harness.registry.host(a.id)?.pinnedHostKey == HostFixtures.keyB)
        #expect(connection.remote?.pinnedHostKey == HostFixtures.keyB)
        await waitUntil { isConnected(connection.store) }
        #expect(connection.status == .connected)
        #expect(connection.changedHostKey == nil)
        #expect(connector.attempts == 2)
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func statusFollowsTheConnectorAndTheStore() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let hosts = harness.makeStore()
        let connection = try #require(hosts.connection(for: a.ref))
        #expect(connection.status == .connecting)
        hosts.startAll()
        let info = PairingInfo(id: "p1", code: "123456", expiresAt: Date(timeIntervalSinceNow: 60))
        harness.box.report(.awaitingPairing(info), for: a.id)
        await waitUntil { connection.status == .awaitingPairing(info) }
        let link = ScriptedLink(welcome: HostFixtures.welcome(host: "a"))
        harness.box.report(.connected, for: a.id)
        harness.box.connector(a.id).enqueue(link)
        await waitUntil { connection.status == .connected }
        // The link drops: the connector's last word was "connected", but the host isn't any more.
        link.drop()
        await waitUntil { connection.status == .connecting }
        // Local has no connector status: connecting until its store connects.
        #expect(hosts.local!.status == .connecting)
        harness.local.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "local")))
        await waitUntil { hosts.local!.status == .connected }
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func startAllAndStopAllAreIdempotent() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let first = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1))
        harness.box.connector(a.id).enqueue(first)
        harness.local.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "local")))
        let hosts = harness.makeStore()
        await hosts.stopAll() // before anything started
        hosts.startAll()
        hosts.startAll()
        let storeA = try #require(hosts.store(for: a.ref))
        await waitUntil { isConnected(storeA) && isConnected(hosts.local!.store) }
        #expect(storeA.loopsStarted == 1)
        #expect(hosts.local!.store.loopsStarted == 1)
        #expect(harness.box.connector(a.id).attempts == 1)
        #expect(harness.local.attempts == 1)
        await hosts.stopAll()
        await hosts.stopAll()
        #expect(first.closed)
        #expect(storeA.link == nil)
        #expect(hosts.local!.store.link == nil)
        // And again after a stop.
        harness.box.connector(a.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 9)))
        hosts.startAll()
        await waitUntil { storeA.lastSeq == 9 }
        #expect(harness.box.connector(a.id).attempts == 2)
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLimitedIdleSessionIsNotCountedAsUnread() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let active = AgentLimit(kind: .session, resetsAt: Date().addingTimeInterval(3_600))
        let past = AgentLimit(kind: .session, resetsAt: Date().addingTimeInterval(-60))
        harness.local.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "local", sessions: [
            HostFixtures.session("l", host: "local", unread: true, limit: active),
            HostFixtures.session("p", host: "local", unread: true, limit: past),
        ])))
        let hosts = harness.makeStore()
        hosts.startAll()
        await waitUntil { isConnected(hosts.local!.store) }
        #expect(hosts.local!.activity == HostActivity(waiting: 0, unread: 1))
        await hosts.stopAll()
    }

    /// #1579: the same counts per space, from the host's own layout; none while it is not connected.
    @Test(.timeLimit(.minutes(1)))
    func activityPerSpaceFollowsTheConnectedHostsLayout() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let session = HostFixtures.session("w", host: "local", status: .waiting)
        let home = SpaceID(host: session.id.host, local: "home"), work = SpaceID(host: session.id.host, local: "work")
        let held = HostFixtures.session("h", host: "local", unread: true)
        var welcome = HostFixtures.welcome(host: "local", sessions: [session, held])
        let main = MergeQueueDestination(remote: "origin", url: "u", branch: "main")
        welcome.snapshot.mergeQueues = [ProjectMergeQueue(
            projectID: held.projectID,
            request: MergeQueueConsentRequest(id: "r", destination: main, verify: nil, sessionID: held.id, requestedAt: .distantPast),
            entries: [QueuedLanding(id: "e", sessionID: held.id, commit: "c", state: .waiting, awaitsConsent: true, submittedAt: .distantPast)])]
        welcome.snapshot.sidebar = SidebarLayout(
            entries: [.project(session.projectID)], spaces: [SidebarSpace(id: home, name: "Home"), SidebarSpace(id: work, name: "Work")],
            projectSpaces: [session.projectID: work])
        harness.local.enqueue(ScriptedLink(welcome: welcome))
        let hosts = harness.makeStore()
        #expect(hosts.local!.spaceActivity.isEmpty)
        hosts.startAll()
        await waitUntil { isConnected(hosts.local!.store) }
        #expect(hosts.local!.spaceActivity == [work: HostActivity(waiting: 2, unread: 0)])
        // #1604: work to approve for landing waits for the person too; the unread session counts once.
        let store = hosts.local!.store
        #expect(store.landingApprovals == [held.id])
        store.mergeQueues = [:]
        #expect(hosts.local!.spaceActivity == [work: HostActivity(waiting: 1, unread: 1)] && hosts.local!.activity == HostActivity(waiting: 1, unread: 1))
        await hosts.stopAll()
        #expect(hosts.local!.spaceActivity.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func activityCountsWaitingAndUnreadOnConnectedHostsOtherThanTheGivenOne() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let b = try harness.registry.add(name: "B", url: HostFixtures.url("b"))
        _ = try harness.registry.add(name: "Offline", url: HostFixtures.url("off"))
        harness.local.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "local", sessions: [
            HostFixtures.session("w", host: "local", status: .waiting),
        ])))
        harness.box.connector(a.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", sessions: [
            HostFixtures.session("w1", host: "a", status: .waiting),
            HostFixtures.session("w2", host: "a", status: .waiting),
            HostFixtures.session("u", host: "a", unread: true),
            HostFixtures.session("r", host: "a", status: .running, unread: true),
            HostFixtures.session("old", host: "a", status: .archived, unread: true),
        ])))
        harness.box.connector(b.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "b", sessions: [
            HostFixtures.session("u", host: "b", unread: true),
        ])))
        let hosts = harness.makeStore()
        hosts.startAll()
        await waitUntil { hosts.hosts.prefix(3).allSatisfy { isConnected($0.store) } }
        #expect(hosts.local!.activity == HostActivity(waiting: 1, unread: 0))
        #expect(hosts.connection(for: a.ref)?.activity == HostActivity(waiting: 2, unread: 1))
        #expect(hosts.activity(excluding: .local) == HostActivity(waiting: 2, unread: 2))
        #expect(hosts.activity(excluding: a.ref) == HostActivity(waiting: 1, unread: 1))
        #expect(hosts.activity(excluding: b.ref) == HostActivity(waiting: 3, unread: 1))
        await hosts.stopAll()
        // Disconnected hosts show no stale counts.
        #expect(hosts.activity(excluding: .local) == HostActivity(waiting: 0, unread: 0))
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewHostsStoreRestartsEveryPersistedHost() async throws {
        let directory = HostFixtures.directory()
        let secrets = InMemorySecretStore()
        let first = Harness(directory: directory, secrets: secrets)
        defer { first.cleanUp() }
        let hosts = first.makeStore()
        let added = try hosts.addHost(name: "A", url: HostFixtures.url("a"))
        guard case .remote(let id) = added.ref else { Issue.record("not remote"); return }
        try first.registry.pin(id, key: HostFixtures.keyA)
        await hosts.stopAll()

        // Relaunch: a new registry over the same file, a new store.
        let second = Harness(directory: directory, secrets: secrets)
        second.box.connector(id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a")))
        let relaunched = second.makeStore()
        #expect(relaunched.hosts.map(\.ref) == [.local, added.ref])
        #expect(relaunched.connection(for: added.ref)?.remote?.pinnedHostKey == HostFixtures.keyA)
        relaunched.startAll()
        let store = try #require(relaunched.store(for: added.ref))
        await waitUntil { isConnected(store) }
        await relaunched.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func updatingAHostRenamesInPlaceAndReconnectsOnANewURL() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let old = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1))
        harness.box.connector(a.id).enqueue(old)
        let hosts = harness.makeStore()
        hosts.startAll()
        let connection = try #require(hosts.connection(for: a.ref))
        await waitUntil { isConnected(connection.store) }

        try await hosts.updateHost(a.id, name: "Studio")
        #expect(connection.name == "Studio")
        #expect(harness.registry.host(a.id)?.name == "Studio")
        #expect(!old.closed)
        #expect(harness.box.made[a.id] == 1)

        // Same URL: no reconnect.
        try await hosts.updateHost(a.id, url: HostFixtures.url("a"))
        #expect(!old.closed)

        harness.box.renew(a.id)
        harness.box.connector(a.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 5)))
        let oldEvents = connection.store.notificationEvents
        try await hosts.updateHost(a.id, url: HostFixtures.url("moved"))
        #expect(old.closed)
        // The replaced store's notification stream ended; the new store has its own.
        var oldIterator = oldEvents.makeAsyncIterator()
        #expect(await oldIterator.next() == nil)
        #expect(harness.box.made[a.id] == 2)
        #expect(harness.box.urls[a.id] == HostFixtures.url("moved"))
        #expect(connection.remote?.url == HostFixtures.url("moved"))
        await waitUntil { connection.store.lastSeq == 5 }

        // A refused change leaves everything as it was.
        await #expect(throws: HostRegistryError.invalidName) { try await hosts.updateHost(a.id, name: " ") }
        #expect(connection.name == "Studio")
        await #expect(throws: HostRegistryError.unknownHost) { try await hosts.updateHost("h-00000000", name: "x") }
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func reconnectRetriesABlockedHost() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        harness.box.connector(a.id).enqueue(failure: RemoteTrustError.pairingDenied)
        let hosts = harness.makeStore()
        hosts.startAll()
        let connection = try #require(hosts.connection(for: a.ref))
        harness.box.report(.pairingDenied, for: a.id)
        await waitUntil { connection.status == .pairingDenied }
        await waitUntil { if case .blocked = connection.store.connection { true } else { false } }
        harness.box.connector(a.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a")))
        await hosts.reconnect(a.ref)
        await waitUntil { connection.status == .connected }
        #expect(harness.box.connector(a.id).attempts == 2)
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func newHeadersAreSavedAndTheHostReconnectsWithThem() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let first = ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 1))
        harness.box.connector(a.id).enqueue(first)
        let hosts = harness.makeStore()
        hosts.startAll()
        let connection = try #require(hosts.connection(for: a.ref))
        await waitUntil { connection.store.lastSeq == 1 }
        harness.box.connector(a.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a", seq: 4)))

        try await hosts.updateHost(a.id, headers: ["CF-Access-Client-Id": "id"])
        #expect(try harness.registry.headers(for: a.id) == ["CF-Access-Client-Id": "id"])
        #expect(connection.remote?.hasHeaderSecrets == true)
        // The connector reads headers on each connect: a reconnect (same connector) applies them.
        #expect(first.closed)
        #expect(harness.box.made[a.id] == 1)
        await waitUntil { connection.store.lastSeq == 4 }

        try await hosts.updateHost(a.id, headers: [:])
        #expect(connection.remote?.hasHeaderSecrets == false)
        #expect(try harness.registry.headers(for: a.id) == [:])
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedUpdateChangesNothing() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let b = try harness.registry.add(name: "B", url: HostFixtures.url("b"))
        let link = ScriptedLink(welcome: HostFixtures.welcome(host: "a"))
        harness.box.connector(a.id).enqueue(link)
        let hosts = harness.makeStore()
        hosts.startAll()
        let connection = try #require(hosts.connection(for: a.ref))
        await waitUntil { isConnected(connection.store) }

        await #expect(throws: HostRegistryError.duplicateURL) { try await hosts.updateHost(a.id, name: "Renamed", url: b.url) }
        await #expect(throws: HostRegistryError.invalidHeader) { try await hosts.updateHost(a.id, name: "Renamed", headers: ["Bad Name": "v"]) }
        #expect(harness.registry.host(a.id)?.name == "A")
        #expect(harness.registry.host(a.id)?.url == HostFixtures.url("a"))
        #expect(connection.name == "A")
        #expect(connection.remote?.url == HostFixtures.url("a"))
        #expect(!link.closed)
        #expect(harness.box.made[a.id] == 1)
        // Renamed outside (another window's store over the same registry): the next update, even a refused one, shows it.
        try harness.registry.rename(a.id, name: "Outside")
        await #expect(throws: HostRegistryError.invalidName) { try await hosts.updateHost(a.id, name: " ") }
        #expect(connection.name == "Outside")
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRemoteWithTheSameHostIDAsAnotherHostIsFlagged() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        // Host ids come from host names, so two Macs can share one.
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let b = try harness.registry.add(name: "B", url: HostFixtures.url("b"))
        let c = try harness.registry.add(name: "C", url: HostFixtures.url("c"))
        let d = try harness.registry.add(name: "D", url: HostFixtures.url("d"))
        harness.local.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "mac")))
        harness.box.connector(a.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "mac")))
        harness.box.connector(b.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "twin")))
        let twinC = ScriptedLink(welcome: HostFixtures.welcome(host: "twin"))
        harness.box.connector(c.id).enqueue(twinC)
        harness.box.connector(d.id).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "d")))
        let hosts = harness.makeStore()
        #expect(hosts.hosts.allSatisfy { !$0.hostIDConflict })
        hosts.startAll()
        await waitUntil { hosts.hosts.allSatisfy { isConnected($0.store) } }
        let flags = hosts.hosts.map(\.hostIDConflict)
        // This Mac is never the one flagged.
        #expect(flags == [false, true, true, true, false])
        // C goes offline: B no longer collides with a connected host.
        twinC.drop()
        await waitUntil { hosts.connection(for: b.ref)?.hostIDConflict == false }
        #expect(hosts.connection(for: c.ref)?.hostIDConflict == false)
        #expect(hosts.connection(for: a.ref)?.hostIDConflict == true)
        // A host added later is checked too.
        let e = try hosts.addHost(name: "E", url: HostFixtures.url("e"))
        guard case .remote(let eID) = e.ref else { Issue.record("not remote"); return }
        harness.box.connector(eID).enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "d")))
        await waitUntil { e.hostIDConflict }
        #expect(hosts.connection(for: d.ref)?.hostIDConflict == true)
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPairingCodeMismatchBlocksUntilRetry() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let connector = harness.box.connector(a.id)
        connector.enqueue(failure: RemoteTrustError.pairingCodeMismatch)
        let hosts = harness.makeStore()
        hosts.startAll()
        let connection = try #require(hosts.connection(for: a.ref))
        await waitUntil { if case .blocked = connection.store.connection { true } else { false } }
        // Maybe a man in the middle: no automatic retry hands it another attempt (and the host another prompt).
        #expect(connection.status == .pairingCodeMismatch)
        #expect(!connection.store.isRunning)
        #expect(connector.attempts == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func anExpiredPairingWaitsForRetryInsteadOfPromptingAgain() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let connector = harness.box.connector(a.id)
        connector.enqueue(failure: RemoteTrustError.pairingExpired)
        let hosts = harness.makeStore()
        hosts.startAll()
        let connection = try #require(hosts.connection(for: a.ref))
        await waitUntil { if case .blocked = connection.store.connection { true } else { false } }
        // Its own error says so, whatever the connector reported last; no backoff, no new prompt on the host.
        #expect(connection.status == .pairingExpired)
        #expect(!connection.store.isRunning)
        #expect(harness.gate.durations.isEmpty)
        #expect(connector.attempts == 1)
        // Retry pairs again.
        connector.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a")))
        await hosts.reconnect(a.ref)
        await waitUntil { connection.status == .connected }
        #expect(connector.attempts == 2)
        await hosts.stopAll()
    }

    /// ADR 0036: a host whose floor is above this app reads `.appOutdated` (update this app), and keeps retrying.
    @Test(.timeLimit(.minutes(1)))
    func aRemoteHostThatOutgrewThisAppReadsAppOutdated() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let connector = harness.box.connector(a.id)
        let mismatch = VersionMismatch(daemonVersion: "9", protocolVersion: ProtocolVersion.current + 3, minimumPeer: ProtocolVersion.current + 1)
        connector.enqueue(failure: ProtocolError(code: .versionMismatch, message: "too old", mismatch: mismatch))
        let hosts = harness.makeStore()
        hosts.startAll()
        let connection = try #require(hosts.connection(for: a.ref))
        await waitUntil { connection.store.connection == .versionMismatch }
        #expect(connection.status == .appOutdated)
        connector.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a")))
        harness.gate.release()
        await waitUntil { connection.status == .connected }
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRemoteVersionMismatchHoldsUntilAConnectSucceeds() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let a = try harness.registry.add(name: "A", url: HostFixtures.url("a"))
        let connector = harness.box.connector(a.id)
        connector.enqueue(failure: ProtocolError(code: .versionMismatch, message: "13 vs 15"))
        let localHook = MismatchRecorder()
        let hosts = harness.makeStore(onLocalVersionMismatch: { info in localHook.record(info); return true })
        hosts.startAll()
        let connection = try #require(hosts.connection(for: a.ref))
        await waitUntil { connection.store.connection == .versionMismatch }
        #expect(connection.status == .versionMismatch)
        // A remote daemon can't be replaced from here: the local hook is never asked, and neither flag is set.
        #expect(localHook.values.isEmpty)
        #expect(!connection.store.awaitingReplace)
        #expect(!connection.store.mismatchPersists)
        // The retry's attempt starts with "connecting": the host still runs another version until shown otherwise.
        let handled = connection.handledReports
        harness.box.report(.connecting, for: a.id)
        await waitUntil { connection.handledReports == handled + 1 }
        #expect(connection.status == .versionMismatch)
        // Still retried with backoff, so updating that host is picked up on its own.
        connector.enqueue(ScriptedLink(welcome: HostFixtures.welcome(host: "a")))
        harness.gate.release()
        await waitUntil { connection.status == .connected }
        await hosts.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLocalVersionMismatchAsksTheLocalHook() async throws {
        let harness = Harness()
        defer { harness.cleanUp() }
        let details = VersionMismatch(daemonVersion: "0.1.0", protocolVersion: 25, runningTerminals: 0, busyAgents: 0)
        harness.local.enqueue(failure: ProtocolError(code: .versionMismatch, message: "old", mismatch: details))
        let localHook = MismatchRecorder()
        let hosts = harness.makeStore(onLocalVersionMismatch: { info in localHook.record(info); return false })
        hosts.startAll()
        await waitUntil { hosts.local!.store.awaitingReplace }
        #expect(localHook.values == [MismatchInfo(message: "old", details: details)])
        await hosts.stopAll()
    }
}
