import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

/// Fakes for an `AppModel` over a `HostsStore` (no daemon, no Keychain, no real `hosts.json`).
@MainActor enum HostScopeFixtures {
    struct NeverConnects: DaemonConnecting {
        func connect() async throws -> any DaemonLink { throw ClientError.connectionClosed }
    }

    /// A link that answers every request with `.accepted` and never drops (a daemon that is just there).
    final class StaticLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let continuation: AsyncStream<SequencedEvent>.Continuation

        init(host: String) {
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test-\(host)", hostID: HostID(rawValue: host),
                snapshot: Snapshot(projects: [], sessions: []), seq: 0
            )
            (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func request(_ request: Request) async throws -> Response { .accepted }
        func close() async { continuation.finish() }
    }

    struct Connects: DaemonConnecting {
        let host: String
        func connect() async throws -> any DaemonLink { StaticLink(host: host) }
    }

    /// Counts the remote connectors made (a URL change makes a new one).
    final class Made: Sendable {
        private let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        func bump() { count.withLock { $0 += 1 } }
    }

    static func directory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "percolator-hostscope-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    static func url(_ name: String) -> URL { URL(string: "wss://\(name).example.com/percolator")! }

    /// A store whose remote hosts never connect (their connector throws) and whose registry lives in a temp file.
    static func hosts(
        local: any DaemonConnecting = NeverConnects(), file: URL? = nil, made: Made = Made(),
        onLocalVersionMismatch: (@Sendable (MismatchInfo) async -> Bool)? = nil,
        backoff: Backoff = Backoff(initial: .seconds(60), maximum: .seconds(60))
    ) -> HostsStore {
        let registry = HostRegistry(file: file ?? directory().appending(path: "hosts.json"), secrets: InMemorySecretStore())
        return HostsStore(
            local: local, onLocalVersionMismatch: onLocalVersionMismatch, registry: registry, backoff: backoff
        ) { _, _ in
            made.bump()
            return NeverConnects()
        }
    }

    /// Hosted unit-test options (never registers or connects) unless `started` asks for a UI-test launch that connects
    /// without registering the agent or touching the system notification centre.
    static func options(started: Bool = false) -> LaunchOptions {
        started
            ? LaunchOptions(arguments: ["Percolator", "-UITesting", "-SkipDaemonRegistration"], environment: [:])
            : LaunchOptions(arguments: ["Percolator"], environment: ["XCTestConfigurationFilePath": "/x"])
    }

    /// Polls `condition` on the main actor until it holds or `timeout` passes.
    static func eventually(timeout: Duration = .seconds(5), _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct HostScopeTests {
    typealias F = HostScopeFixtures

    /// Uploads are pruned to the host's agents only while connected: a dropped link (sessions not current) keeps them all.
    @Test func attachmentUploadsArePrunedOnlyWhileConnected() {
        let host = HostID(rawValue: "h")
        let agent = AgentID(host: host, local: "a")
        let session = Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main",
            workspace: .root, status: .idle, agents: [Agent(id: agent, conversationID: nil, previousConversationIDs: [])],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
        #expect(HostScope.agentsToKeep(sessions: [session], connection: .connected(daemonVersion: "1")) == [agent])
        #expect(HostScope.agentsToKeep(sessions: [], connection: .connected(daemonVersion: "1")) == [])
        #expect(HostScope.agentsToKeep(sessions: [], connection: .reconnecting(attempt: 1)) == nil)
        #expect(HostScope.agentsToKeep(sessions: [session], connection: .connecting) == nil)
    }

    @Test func eachScopeHasItsOwnAttachmentPreviewsAndUploads() {
        let model = AppModel(options: F.options(), hosts: F.hosts())
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        #expect(model.local.attachmentUploads.uploads(for: agent) === model.local.attachmentUploads.uploads(for: agent))
    }

    /// #323: one `BrowserTabModel` per tab while shown, none kept warm after the last release.
    @Test func browserTabModelsAreSharedPerTabAndNotKeptWarm() {
        let model = AppModel(options: F.options(), hosts: F.hosts())
        let host = HostID(rawValue: "h")
        let key = BrowserTabKey(session: SessionID(host: host, local: "s"), tab: BrowserTabID(host: host, local: "b"))
        let first = model.local.browserTabs.acquire(key)
        #expect(model.local.browserTabs.acquire(key) === first)
        model.local.browserTabs.release(key)
        #expect(model.local.browserTabs.existing(key) === first)
        model.local.browserTabs.release(key)
        #expect(model.local.browserTabs.existing(key) == nil, "no warm capacity")
        let next = model.local.browserTabs.acquire(key)
        #expect(next !== first)
        model.local.browserTabs.release(key)
    }

    @Test func browserMediaSessionsAreSharedPerTabWithTheirDecoderAndBudget() {
        let model = AppModel(options: F.options(), hosts: F.hosts())
        let host = HostID(rawValue: "h")
        let key = BrowserTabKey(session: SessionID(host: host, local: "s"), tab: BrowserTabID(host: host, local: "b"))
        let scope = model.local
        scope.browserMediaDecoders.setBudget(5000, for: key)
        let first = scope.browserMedia.acquire(key)
        let decoder = scope.browserMediaDecoders.decoder(for: key)
        #expect(decoder != nil)
        // The budget is taken by the session that was made; a second view shares it and its decoder.
        #expect(scope.browserMediaDecoders.takeBudget(key) == BrowserMediaDecoders.defaultMaxPixels)
        #expect(scope.browserMedia.acquire(key) === first)
        #expect(scope.browserMediaDecoders.decoder(for: key) === decoder)
        scope.browserMedia.release(key)
        scope.browserMedia.release(key)
        #expect(scope.browserMedia.existing(key) == nil, "no warm capacity")
        scope.browserMediaDecoders.forget(key)
        #expect(scope.browserMediaDecoders.decoder(for: key) == nil)
        let next = scope.browserMedia.acquire(key)
        #expect(next !== first)
        #expect(scope.browserMediaDecoders.decoder(for: key) !== decoder, "a new session gets a new decoder")
        scope.browserMedia.release(key)
    }

    @Test func nilAndLocalResolveToThisMac() {
        let model = AppModel(options: F.options(), hosts: F.hosts())
        #expect(model.scope(for: nil) === model.local)
        #expect(model.scope(for: .local) === model.local)
        #expect(model.local.ref == .local)
        #expect(model.local.connection === model.hosts.local)
        #expect(model.store === model.hosts.local.store)
    }

    @Test func aKnownRemoteHasItsOwnScopeAndAnUnknownOneHasNone() throws {
        let hosts = F.hosts()
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = AppModel(options: F.options(), hosts: hosts)

        let scope = try #require(model.scope(for: remote.ref))
        #expect(scope.ref == remote.ref)
        #expect(scope.connection === remote)
        #expect(scope.store === remote.store)
        #expect(scope !== model.local)
        // Asked again: the same scope (registries are shared by every window on that host).
        #expect(model.scope(for: remote.ref) === scope)
        #expect(model.scope(for: .remote("nope")) == nil)
    }

    @Test func answeringAnApprovalForAVanishedHostIsANoOp() async {
        let model = AppModel(options: F.options(), hosts: F.hosts())
        await model.answerApproval(host: .remote("gone"), session: SessionID(host: HostID(rawValue: "g"), local: "s"), request: "r1", allow: true)
        #expect(model.scope(for: .remote("gone")) == nil)
    }

    @Test func aWindowShowsItsKnownHostElseThisMac() async throws {
        let hosts = F.hosts()
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = AppModel(options: F.options(), hosts: hosts)
        #expect(model.shownScope(for: nil) === model.local)
        #expect(model.shownScope(for: remote.ref).connection === remote)
        #expect(model.shownScope(for: .remote("gone")) === model.local)
        try await hosts.removeHost(remote.remote!.id)
        #expect(model.shownScope(for: remote.ref) === model.local)
    }

    @Test func scopesListThisMacFirstThenEveryRemote() throws {
        let hosts = F.hosts()
        let a = try hosts.addHost(name: "A", url: F.url("a"))
        let b = try hosts.addHost(name: "B", url: F.url("b"))
        let model = AppModel(options: F.options(), hosts: hosts)
        #expect(model.scopes.map(\.ref) == [.local, a.ref, b.ref])
        #expect(model.scopes.first === model.local)
    }

    @Test func aHostsBrowserDataStoreIsMadeOnceAndIsEphemeralUnderUITests() {
        let model = AppModel(options: F.options(started: true), hosts: F.hosts())
        let store = model.local.browserDataStore
        #expect(model.local.browserDataStore === store)
        #expect(!store.isPersistent)
    }

    @Test func linkPreviewersAreNamedForTheirHostAndMadePerSurface() throws {
        let hosts = F.hosts()
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = AppModel(options: F.options(), hosts: hosts)
        let scope = try #require(model.scope(for: remote.ref))
        let scene = SceneModel()
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        // This Mac's card has no "via" footer; a remote's names its host.
        #expect(model.local.linkPreviewer(scene: scene, session: session).hostName == nil)
        #expect(scope.linkPreviewer(scene: scene, session: session).hostName == "Studio")
        // Each agent surface keeps its own (it opens links for its session and window); the transcript compares by identity.
        #expect(scope.linkPreviewer(scene: scene, session: session) !== scope.linkPreviewer(scene: scene, session: session))
    }

    @Test func aURLChangeRebuildsTheScopeOnTheNewStore() async throws {
        let made = F.Made()
        let hosts = F.hosts(made: made)
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = AppModel(options: F.options(), hosts: hosts)
        let before = try #require(model.scope(for: remote.ref))
        let oldStore = remote.store

        try await hosts.updateHost(remote.remote!.id, url: F.url("studio-2"))

        #expect(remote.store !== oldStore)
        #expect(made.value == 2)
        // The model rebuilds the scope when it notices the new store, not when a view asks for it.
        #expect(await F.eventually { model.scope(for: remote.ref) !== before })
        let after = try #require(model.scope(for: remote.ref))
        #expect(after !== before)
        #expect(after.store === remote.store)
        #expect(after.connection === remote)
        #expect(model.scopes.count == 2)
    }

    @Test func onceStartedEveryScopeIsObservedAndARebuiltOneReplacesTheOldObserver() async throws {
        let hosts = F.hosts(local: F.Connects(host: "this-mac"))
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = AppModel(options: F.options(started: true), hosts: hosts)
        let unstarted = try #require(model.scope(for: remote.ref))
        #expect(!unstarted.notifications.isObserving)
        #expect(!unstarted.notifications.isFollowingEvents)

        model.start()
        #expect(model.local.notifications.isObserving)
        #expect(model.local.notifications.isFollowingEvents)
        let before = try #require(model.scope(for: remote.ref))
        #expect(before === unstarted)
        #expect(before.notifications.isObserving)
        #expect(before.notifications.isFollowingEvents)

        try await hosts.updateHost(remote.remote!.id, url: F.url("studio-2"))
        #expect(await F.eventually { model.scope(for: remote.ref) !== before })
        let after = try #require(model.scope(for: remote.ref))
        #expect(after.notifications.isObserving)
        #expect(after.notifications.isFollowingEvents)
        #expect(!before.notifications.isObserving)
        #expect(!before.notifications.isFollowingEvents)

        try await hosts.removeHost(remote.remote!.id)
        #expect(model.scopes.count == 1)
        #expect(await F.eventually { !after.notifications.isObserving && !after.notifications.isFollowingEvents })
        await hosts.stopAll()
    }

    /// `stop()` is for good: observing again follows neither the sessions nor the events.
    @Test func observingAfterStopDoesNothing() async throws {
        let hosts = F.hosts(local: F.Connects(host: "this-mac"))
        let model = AppModel(options: F.options(started: true), hosts: hosts)
        let scope = model.local
        scope.start()
        #expect(scope.notifications.isObserving)
        scope.stop()
        #expect(!scope.notifications.isObserving)
        scope.notifications.observe(scope.store)
        #expect(!scope.notifications.isObserving)
        #expect(!scope.notifications.isFollowingEvents)
        await hosts.stopAll()
    }

    @Test func aStartedScopeFollowsItsQueueAndARemovedOrReplacedOneStops() async throws {
        let hosts = F.hosts(local: F.Connects(host: "this-mac"))
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = AppModel(options: F.options(started: true), hosts: hosts)
        let unstarted = try #require(model.scope(for: remote.ref))
        #expect(!unstarted.slots.isFollowing)
        #expect(!unstarted.notifications.isObservingSlots)

        model.start()
        #expect(model.local.slots.isFollowing)
        #expect(model.local.notifications.isObservingSlots)
        #expect(unstarted.slots.isFollowing)

        try await hosts.updateHost(remote.remote!.id, url: F.url("studio-2"))
        #expect(await F.eventually { model.scope(for: remote.ref) !== unstarted })
        let replaced = try #require(model.scope(for: remote.ref))
        #expect(replaced.slots.isFollowing)
        #expect(replaced.notifications.isObservingSlots)
        #expect(await F.eventually { !unstarted.slots.isFollowing })
        #expect(!unstarted.notifications.isObservingSlots)

        try await hosts.removeHost(remote.remote!.id)
        #expect(await F.eventually { !replaced.slots.isFollowing && !replaced.notifications.isObservingSlots })
        await hosts.stopAll()
    }

    @Test func aStartedScopeDroppedWithoutStopLetsGoOfItselfAndItsQueue() async throws {
        let hosts = F.hosts(local: F.Connects(host: "this-mac"))
        weak var weakScope: HostScope?
        weak var weakSlots: SlotQueue?
        do {
            let scope = HostScope(connection: hosts.local, isUITesting: false, viewing: { [] })
            scope.start()
            #expect(scope.slots.isFollowing)
            #expect(scope.notifications.isObservingSlots)
            weakScope = scope
            weakSlots = scope.slots
        }
        #expect(await F.eventually { weakScope == nil && weakSlots == nil })
        await hosts.stopAll()
    }

    @Test func onlyARemoteHostGetsPortForwardsAndStopClosesThem() async throws {
        let hosts = F.hosts()
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let local = HostScope(connection: hosts.local, isUITesting: false, viewing: { [] })
        #expect(local.portForwards == nil)
        let scope = HostScope(connection: remote, isUITesting: false, viewing: { [] })
        let forwards = try #require(scope.portForwards)
        scope.stop()
        #expect(try await Self.closes(forwards))
        await hosts.stopAll()
    }

    /// #278: auto-forwards exist only for a remote host; a hold follows the session's ports (its registry entry is held,
    /// so the daemon polls) and `stop()` closes them, giving the follow back, before the forwards close.
    @Test func onlyARemoteHostGetsAutoForwardersAndStopClosesThem() async throws {
        let hosts = F.hosts()
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let local = HostScope(connection: hosts.local, isUITesting: false, viewing: { [] })
        #expect(local.autoForwarders == nil)
        let on = PortForwardSettings(sameLocalPort: false, autoForward: true, denied: PortSet(parsing: ""), fallback: nil)
        let scope = HostScope(connection: remote, isUITesting: false, portForwardSettings: { on }, viewing: { [] })
        let auto = try #require(scope.autoForwarders)
        let forwards = try #require(scope.portForwards)
        let session = SessionID(host: HostID(rawValue: "studio"), local: "s")
        let hold = auto.hold(session: session)
        #expect(scope.portsSessions.existing(session) != nil)
        scope.stop()
        #expect(await F.eventually { auto.isClosed && scope.portsSessions.existing(session) == nil })
        #expect(try await Self.closes(forwards))
        await hold.release()
        await hosts.stopAll()
    }

    /// The adapter yields a session's ports only while live (leases survive loading, reconnecting and unavailable) and
    /// drops values outside 1...65535.
    @Test func autoForwardSnapshotsAreLiveOnlyAndInRange() {
        let terminal = TerminalID(host: HostID(rawValue: "h"), local: "t")
        let servers = [0, 3000, 70_000].map {
            DiscoveredServer(port: $0, url: "http://localhost:\($0)", processName: "x", pid: 1, source: .terminal(terminal))
        }
        #expect(PortsAutoForwardSource.snapshot(phase: .live, servers: servers) == [3000])
        #expect(PortsAutoForwardSource.snapshot(phase: .live, servers: []) == [])
        #expect(PortsAutoForwardSource.snapshot(phase: .loading, servers: []) == nil)
        #expect(PortsAutoForwardSource.snapshot(phase: .reconnecting, servers: servers) == nil)
        #expect(PortsAutoForwardSource.snapshot(phase: .unavailable("no"), servers: []) == nil)
    }

    /// A removed host's scope is stopped by the app, and with it its forwards (their listeners) close.
    @Test func aRemovedHostClosesItsForwards() async throws {
        let hosts = F.hosts(local: F.Connects(host: "this-mac"))
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = AppModel(options: F.options(started: true), hosts: hosts)
        model.start()
        let forwards = try #require(model.scope(for: remote.ref)?.portForwards)
        try await hosts.removeHost(remote.remote!.id)
        #expect(try await Self.closes(forwards))
        await hosts.stopAll()
    }

    /// `stop()` closes the forwards in a task: polls until a lease is refused with `.closed` (a lease taken before that
    /// is given back).
    private static func closes(_ forwards: PortForwards) async throws -> Bool {
        for _ in 0..<200 {
            do {
                let lease = try await forwards.lease(remotePort: 3000)
                await lease.release()
            } catch PortForwardError.closed {
                return true
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func aRenameKeepsTheScope() async throws {
        let hosts = F.hosts()
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = AppModel(options: F.options(), hosts: hosts)
        let before = try #require(model.scope(for: remote.ref))

        try await hosts.updateHost(remote.remote!.id, name: "Studio 2")

        #expect(model.scope(for: remote.ref) === before)
    }

    @Test func aRemovedHostDropsItsScope() async throws {
        let hosts = F.hosts()
        let a = try hosts.addHost(name: "A", url: F.url("a"))
        let b = try hosts.addHost(name: "B", url: F.url("b"))
        let model = AppModel(options: F.options(), hosts: hosts)
        #expect(model.scopes.count == 3)

        try await hosts.removeHost(a.remote!.id)

        // Gone at once for lookups; the cache lets go once the model notices.
        #expect(model.scope(for: a.ref) == nil)
        #expect(model.scopes.map(\.ref) == [.local, b.ref])
        #expect(await F.eventually { model.cachedScopeCount == 1 })
        #expect(model.scope(for: nil) === model.local)
    }

    @Test func aRemovedHostIsForgottenEvenIfOnlyAskedForByRef() async throws {
        let hosts = F.hosts()
        let a = try hosts.addHost(name: "A", url: F.url("a"))
        let model = AppModel(options: F.options(), hosts: hosts)
        _ = model.scope(for: a.ref)
        try await hosts.removeHost(a.remote!.id)
        #expect(model.scope(for: .local) === model.local)
        #expect(await F.eventually { model.cachedScopeCount == 0 })
    }

    @Test func lookingUpAScopeChangesNothing() throws {
        let hosts = F.hosts()
        let a = try hosts.addHost(name: "A", url: F.url("a"))
        let model = AppModel(options: F.options(), hosts: hosts)
        let scope = try #require(model.scope(for: a.ref))
        #expect(model.cachedScopeCount == 1)
        // Unknown hosts get no scope, and asking (as view bodies do) builds or drops nothing.
        #expect(model.scope(for: .remote("nope")) == nil)
        _ = model.scopes
        _ = model.shownScope(for: .remote("gone"))
        #expect(model.cachedScopeCount == 1)
        #expect(model.scope(for: a.ref) === scope)
    }

    @Test func switchingToAnotherHostInTheSameConnectionStateStillChangesTheShownStore() throws {
        let hosts = F.hosts()
        let a = try hosts.addHost(name: "A", url: F.url("a"))
        let b = try hosts.addHost(name: "B", url: F.url("b"))
        #expect(a.store.connection == b.store.connection)
        #expect(ShownStore(a.store) != ShownStore(b.store))
        #expect(ShownStore(a.store) == ShownStore(a.store))
    }

    @Test func knownHostsAreThisMacAndTheRegistrysRemotes() async throws {
        let hosts = F.hosts()
        let a = try hosts.addHost(name: "A", url: F.url("a"))
        let model = AppModel(options: F.options(), hosts: hosts)
        #expect(model.knownHostRefs == [.local, a.ref])
        try await hosts.removeHost(a.remote!.id)
        #expect(model.knownHostRefs == [.local])
    }

    @Test func aHostAddedLaterGetsAScopeObservedOnceStarted() async throws {
        let hosts = F.hosts(local: F.Connects(host: "this-mac"))
        let model = AppModel(options: F.options(started: true), hosts: hosts)
        model.start()
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        #expect(await F.eventually { model.scope(for: remote.ref) != nil })
        let scope = try #require(model.scope(for: remote.ref))
        #expect(scope.connection === remote)
        #expect(scope.notifications.isObserving)
        #expect(model.scopes.map(\.ref) == [.local, remote.ref])
        await hosts.stopAll()
    }

    @Test func aRemoteThatCannotConnectLeavesThisMacConnected() async throws {
        let hosts = F.hosts(local: F.Connects(host: "this-mac"))
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = AppModel(options: F.options(started: true), hosts: hosts)
        model.start()
        #expect(model.hasStarted)

        let connected = await F.eventually {
            if case .connected = model.local.store.connection { true } else { false }
        }
        #expect(connected)
        #expect(model.local.store.hostID == HostID(rawValue: "this-mac"))
        if case .connected = remote.store.connection { Issue.record("the remote never connects") }
        #expect(model.scopes.count == 2)
        await hosts.stopAll()
    }

    @Test func aHostedUnitTestRunConnectsNoHost() async throws {
        let hosts = F.hosts(local: F.Connects(host: "this-mac"))
        _ = try hosts.addHost(name: "Studio", url: F.url("studio"))
        await hosts.stopAll()
        let model = AppModel(options: F.options(), hosts: hosts)
        model.start()
        #expect(!model.hasStarted)
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.local.store.connection == .connecting)
        #expect(model.local.store.hostID == nil)
    }
}

/// The scope's provider-list watch (#235): what reaches `onProviders`, and each connection's first list as a baseline.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostScopeProvidersTests {
    typealias F = HostScopeFixtures
    nonisolated static let host = HostID(rawValue: "this-mac")
    nonisolated static let codex = ProviderID("codex")
    static let claude = ProviderInfo(id: .claude, displayName: "Claude", available: true)
    static let codexUp = ProviderInfo(id: codex, displayName: "Codex", available: true)
    static let codexDown = ProviderInfo(id: codex, displayName: "Codex", available: false, unavailableReason: "codex not found")
    /// A project whose new sessions start on Codex: a Codex loss has something to report.
    nonisolated static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/p", isGitRepository: false, defaultProvider: codex)

    /// A daemon whose Welcome lists `providers`; the test pushes events and drops the link.
    final class ProvidersLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let continuation: AsyncStream<SequencedEvent>.Continuation
        private let seq = Mutex<UInt64>(0)

        init(providers: [ProviderInfo]) {
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostScopeProvidersTests.host,
                snapshot: Snapshot(
                    projects: [HostScopeProvidersTests.project], sessions: [], providers: providers, modelCatalogs: [:],
                    slashCommands: [:], slashCommandDetails: [:]),
                seq: 0)
            (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func send(_ event: Event) {
            let next = seq.withLock { value -> UInt64 in
                value += 1
                return value
            }
            continuation.yield(SequencedEvent(seq: next, event: event))
        }

        /// The daemon went away (restart).
        func drop() { continuation.finish() }

        func request(_ request: Request) async throws -> Response { .accepted }
        func close() async { continuation.finish() }
    }

    /// Hands out the links in order; each after the first only once `allowNext()` is called (a restarting daemon).
    final class SequenceConnector: DaemonConnecting, Sendable {
        private let links: Mutex<[ProvidersLink]>
        private let handed = Mutex(0)
        private let gate: AsyncStream<Void>
        private let gateContinuation: AsyncStream<Void>.Continuation

        init(_ links: [ProvidersLink]) {
            self.links = Mutex(links)
            (gate, gateContinuation) = AsyncStream.makeStream(of: Void.self)
        }

        func allowNext() { gateContinuation.yield() }

        func connect() async throws -> any DaemonLink {
            if handed.withLock({ $0 }) > 0 {
                for await _ in gate { break }
            }
            guard let link = links.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw ClientError.connectionClosed }
            handed.withLock { $0 += 1 }
            return link
        }
    }

    final class Recorder {
        var lists: [[ProviderInfo]] = []
        var resets = 0
    }

    static var fastBackoff: Backoff { Backoff(initial: .milliseconds(10), maximum: .milliseconds(10)) }

    /// A started scope reports the Welcome's list and every `providers` event; `stop()` ends the watch.
    @Test(.timeLimit(.minutes(1)))
    func aStartedScopeReportsEveryProviderListUntilStopped() async throws {
        let link = ProvidersLink(providers: [Self.claude, Self.codexUp])
        let hosts = F.hosts(local: SequenceConnector([link]))
        let scope = HostScope(connection: hosts.local, isUITesting: false, viewing: { [] })
        let recorder = Recorder()
        scope.onProviders = { ref, list, projects, _ in
            #expect(ref == .local)
            #expect(projects == [Self.project])
            recorder.lists.append(list)
        }
        scope.onProvidersReset = { _ in recorder.resets += 1 }
        hosts.local.store.start()
        scope.start()
        #expect(await F.eventually { recorder.lists == [[Self.claude, Self.codexUp]] })
        #expect(recorder.resets == 1)

        link.send(.providersUpdated([Self.claude, Self.codexDown]))
        #expect(await F.eventually { recorder.lists.count == 2 })
        #expect(recorder.lists.last == [Self.claude, Self.codexDown])
        #expect(recorder.resets == 1)

        scope.stop()
        link.send(.providersUpdated([Self.claude, Self.codexUp]))
        #expect(await F.eventually { hosts.local.store.lastSeq == 2 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(recorder.lists.count == 2)
        await hosts.stopAll()
    }

    /// A restarted daemon's first Welcome may list a provider unavailable (its shell environment isn't captured yet):
    /// that list is a new baseline, never a loss. A later flip on the new connection still is one.
    @Test(.timeLimit(.minutes(1)))
    func aReconnectRebaselinesAndALaterFlipStillFires() async throws {
        let first = ProvidersLink(providers: [Self.claude, Self.codexUp])
        let second = ProvidersLink(providers: [Self.claude, Self.codexDown])
        let connector = SequenceConnector([first, second])
        let hosts = F.hosts(local: connector, backoff: Self.fastBackoff)
        let model = AppModel(options: F.options(started: true), hosts: hosts)
        model.start()
        #expect(await F.eventually { HostScope.isConnected(model.local.store.connection) })
        // The first connection's list is the baseline before the drop.
        try await Task.sleep(for: .milliseconds(50))

        first.drop()
        #expect(await F.eventually { !HostScope.isConnected(model.local.store.connection) })
        connector.allowNext()
        #expect(await F.eventually {
            HostScope.isConnected(model.local.store.connection) && model.local.store.providers == [Self.claude, Self.codexDown]
        })
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.providerLosses.isEmpty)

        second.send(.providersUpdated([Self.claude, Self.codexUp]))
        #expect(await F.eventually { model.local.store.lastSeq == 1 })
        try await Task.sleep(for: .milliseconds(50))
        second.send(.providersUpdated([Self.claude, Self.codexDown]))
        #expect(await F.eventually { model.providerLosses.count == 1 })
        #expect(model.providerLosses.first?.provider == Self.codexDown)
        #expect(model.providerLosses.first?.projects == [Self.project])
        await hosts.stopAll()
    }

    /// A host whose store is replaced (URL change) starts over: the old store's list is no baseline for the new one's.
    @Test func aReplacedStoreRebaselines() async throws {
        let hosts = F.hosts()
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = AppModel(options: F.options(), hosts: hosts)
        let before = try #require(model.scope(for: remote.ref))
        model.providersChanged(on: remote.ref, providers: [Self.claude, Self.codexUp], projects: [Self.project], sessions: [])

        try await hosts.updateHost(remote.remote!.id, url: F.url("studio-2"))
        #expect(await F.eventually { model.scope(for: remote.ref) !== before })

        model.providersChanged(on: remote.ref, providers: [Self.claude, Self.codexDown], projects: [Self.project], sessions: [])
        #expect(model.providerLosses.isEmpty)
        // The control: on the same store, that flip is a loss.
        model.providersChanged(on: remote.ref, providers: [Self.claude, Self.codexUp], projects: [Self.project], sessions: [])
        model.providersChanged(on: remote.ref, providers: [Self.claude, Self.codexDown], projects: [Self.project], sessions: [])
        #expect(model.providerLosses.count == 1)
    }
}
