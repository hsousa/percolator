import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct HostScopeTests {
    typealias F = HostFixtures

    static func scope(_ hosts: HostsStore) -> HostScope {
        HostScope(connection: hosts.local!, isUITesting: false, viewing: { [] })
    }

    static func tabKey() -> BrowserTabKey {
        let host = HostID(rawValue: "h")
        return BrowserTabKey(session: SessionID(host: host, local: "s"), tab: BrowserTabID(host: host, local: "b"))
    }

    /// Uploads are pruned to the host's agents only while connected: a dropped link (sessions not current) keeps them all.
    @Test func attachmentUploadsArePrunedOnlyWhileConnected() {
        let host = HostID(rawValue: "h")
        let agent = AgentID(host: host, local: "a")
        #expect(HostScope.agentsToKeep(agents: [agent], connection: .connected(daemonVersion: "1")) == [agent])
        #expect(HostScope.agentsToKeep(agents: [], connection: .connected(daemonVersion: "1")) == [])
        #expect(HostScope.agentsToKeep(agents: [], connection: .reconnecting(attempt: 1)) == nil)
        #expect(HostScope.agentsToKeep(agents: [agent], connection: .connecting) == nil)
    }

    @Test func aScopeFollowsTheStoreItWasBuiltFor() {
        let hosts = F.hosts()
        let scope = Self.scope(hosts)
        #expect(scope.ref == .local)
        #expect(scope.store === hosts.local!.store)
        #expect(scope.isCurrent)
        #expect(scope.previewHostName == nil, "This Mac's link cards name no host")
    }

    @Test func aScopeKeepsOneUploadsPerAgent() {
        let scope = Self.scope(F.hosts())
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        #expect(scope.attachmentUploads.uploads(for: agent) === scope.attachmentUploads.uploads(for: agent))
    }

    /// #732: one layout store per agent, living as long as its warm `AgentSession`: kept while the session is held or
    /// warm, dropped when the session stops (evicted past `warmSessions`) and on `stop()`.
    @Test func transcriptLayoutsLiveAndGoWithTheWarmAgentSession() async {
        let hosts = F.hosts()
        let scope = Self.scope(hosts)
        let host = HostID(rawValue: "h")
        let agents = (0 ... HostScope.warmSessions).map { AgentID(host: host, local: "a\($0)") }
        let store = scope.transcriptLayouts.store(for: agents[0])
        #expect(scope.transcriptLayouts.store(for: agents[0]) === store)
        let lease = SessionLease.acquire(agents[0], from: scope.agentSessions)
        lease.release()
        #expect(scope.transcriptLayouts.existing(agents[0]) === store, "warm: kept")
        for agent in agents.dropFirst() { SessionLease.acquire(agent, from: scope.agentSessions).release() }
        #expect(scope.transcriptLayouts.existing(agents[0]) == nil, "evicted with its session")
        #expect(store.isClosed)
        let other = scope.transcriptLayouts.store(for: agents[1])
        scope.stop()
        #expect(scope.transcriptLayouts.existing(agents[1]) == nil)
        #expect(other.isClosed)
        await hosts.stopAll()
    }

    /// #733: a transcript's source finds the agent's store per use; after the store is dropped, the next use starts a
    /// fresh one (never the closed store).
    @Test func aTranscriptLayoutSourceLooksTheAgentsStoreUpPerUse() async {
        let hosts = F.hosts()
        let scope = Self.scope(hosts)
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        let source = TranscriptLayoutSource(scope: scope, agent: agent)
        #expect(source == TranscriptLayoutSource(scope: scope, agent: agent))
        #expect(source != TranscriptLayoutSource(scope: scope, agent: AgentID(host: HostID(rawValue: "h"), local: "b")))
        let store = source.store
        #expect(scope.transcriptLayouts.existing(agent) === store)
        scope.transcriptLayouts.drop(agent)
        #expect(source.store !== store)
        #expect(!source.store.isClosed)
        scope.stop()
        await hosts.stopAll()
    }

    @Test func layoutStoresRetainOnlyTheAgentsKept() {
        let stores = TranscriptLayoutStores()
        let host = HostID(rawValue: "h")
        let kept = AgentID(host: host, local: "a")
        let gone = AgentID(host: host, local: "b")
        let keptStore = stores.store(for: kept)
        let goneStore = stores.store(for: gone)
        stores.retain([kept])
        #expect(stores.existing(kept) === keptStore)
        #expect(stores.existing(gone) == nil)
        #expect(goneStore.isClosed && !keptStore.isClosed)
    }

    /// #323: one `BrowserTabModel` per tab while shown, none kept warm after the last release.
    @Test func browserTabModelsAreSharedPerTabAndNotKeptWarm() {
        let scope = Self.scope(F.hosts())
        let key = Self.tabKey()
        let first = scope.browserTabs.acquire(key)
        #expect(scope.browserTabs.acquire(key) === first)
        scope.browserTabs.release(key)
        #expect(scope.browserTabs.existing(key) === first)
        scope.browserTabs.release(key)
        #expect(scope.browserTabs.existing(key) == nil, "no warm capacity")
        let next = scope.browserTabs.acquire(key)
        #expect(next !== first)
        scope.browserTabs.release(key)
    }

    /// #707: one `SlotTimeline` per job while a window shows it (a connection holds one follow per job), none kept warm.
    @Test func slotTimelinesAreSharedPerJobAndNotKeptWarm() {
        let scope = Self.scope(F.hosts())
        let first = scope.slotTimelines.acquire("xcode:7")
        #expect(first.jobID == "xcode:7")
        #expect(scope.slotTimelines.acquire("xcode:7") === first)
        #expect(scope.slotTimelines.acquire("xcode:8") !== first)
        scope.slotTimelines.release("xcode:8")
        scope.slotTimelines.release("xcode:7")
        #expect(scope.slotTimelines.existing("xcode:7") === first)
        scope.slotTimelines.release("xcode:7")
        #expect(scope.slotTimelines.existing("xcode:7") == nil, "no warm capacity")
    }

    @Test func browserMediaSessionsAreSharedPerTabWithTheirDecoderAndBudget() {
        let scope = Self.scope(F.hosts())
        let key = Self.tabKey()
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

    @Test func budgetIsTheBackingPixelsClamped() {
        let range = BrowserMediaAttachParams.maxPixelsRange
        #expect(BrowserMediaDecoders.maxPixels(size: CGSize(width: 800, height: 600), scale: 2) == 1600 * 1200)
        #expect(BrowserMediaDecoders.maxPixels(size: CGSize(width: 10, height: 10), scale: 1) == range.lowerBound)
        #expect(BrowserMediaDecoders.maxPixels(size: CGSize(width: 10000, height: 10000), scale: 2) == range.upperBound)
        #expect(BrowserMediaDecoders.maxPixels(size: .zero, scale: 2) == BrowserMediaDecoders.defaultMaxPixels)
        #expect(BrowserMediaDecoders.maxPixels(size: CGSize(width: CGFloat.infinity, height: 1), scale: 2) == BrowserMediaDecoders.defaultMaxPixels)
        #expect(BrowserMediaDecoders.maxPixels(size: CGSize(width: 800, height: 600), scale: .nan) == 800 * 600)
    }

    /// #265: a tab moved to another region is a new view; SwiftUI may run the old one's `onDisappear` (release) before
    /// the new one's `onAppear` (acquire). The scope's agent and terminal registries are warm, so the last release keeps
    /// the session running and the re-acquire gets the same one: no stop, no re-subscribe, in-flight state kept.
    @Test func aTabMovedBetweenRegionsKeepsItsSharedAgentAndTerminalSessions() async {
        let hosts = F.hosts()
        let scope = Self.scope(hosts)
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        let terminal = TerminalID(host: HostID(rawValue: "h"), local: "t")

        let agentLease = SessionLease.acquire(agent, from: scope.agentSessions)
        agentLease.release() // the old view went first
        #expect(scope.agentSessions.existing(agent) === agentLease.session)
        let movedAgent = SessionLease.acquire(agent, from: scope.agentSessions)
        #expect(movedAgent.session === agentLease.session)

        let terminalLease = SessionLease.acquire(terminal, from: scope.terminalSessions)
        terminalLease.release()
        #expect(scope.terminalSessions.existing(terminal) === terminalLease.session)
        let movedTerminal = SessionLease.acquire(terminal, from: scope.terminalSessions)
        #expect(movedTerminal.session === terminalLease.session)

        movedAgent.release()
        movedTerminal.release()
        await hosts.stopAll()
    }

    @Test func aStartedScopeFollowsItsNotificationsAndQueueUntilStopped() async {
        let hosts = F.hosts(local: F.Connects(host: "this-mac"))
        let scope = Self.scope(hosts)
        #expect(!scope.notifications.isObserving)
        #expect(!scope.slots.isFollowing)
        scope.start()
        #expect(scope.notifications.isObserving)
        #expect(scope.notifications.isFollowingEvents)
        #expect(scope.notifications.isObservingSlots)
        #expect(scope.slotLinger.isObservingSlots, "the footer's rows don't follow the queue (#746)")
        #expect(scope.slots.isFollowing)
        scope.stop()
        #expect(!scope.notifications.isObserving)
        #expect(!scope.notifications.isObservingSlots)
        #expect(!scope.slotLinger.isObservingSlots)
        #expect(await F.eventually { !scope.slots.isFollowing })
        await hosts.stopAll()
    }

    /// `stop()` is for good: observing again follows neither the sessions nor the events.
    @Test func observingAfterStopDoesNothing() async {
        let hosts = F.hosts(local: F.Connects(host: "this-mac"))
        let scope = Self.scope(hosts)
        scope.start()
        #expect(scope.notifications.isObserving)
        scope.stop()
        #expect(!scope.notifications.isObserving)
        scope.notifications.observe(scope.store)
        #expect(!scope.notifications.isObserving)
        #expect(!scope.notifications.isFollowingEvents)
        await hosts.stopAll()
    }

    @Test func aStartedScopeDroppedWithoutStopLetsGoOfItselfAndItsQueue() async {
        let hosts = F.hosts(local: F.Connects(host: "this-mac"))
        weak var weakScope: HostScope?
        weak var weakSlots: SlotQueue?
        do {
            let scope = Self.scope(hosts)
            scope.start()
            #expect(scope.slots.isFollowing)
            #expect(scope.notifications.isObservingSlots)
            weakScope = scope
            weakSlots = scope.slots
        }
        #expect(await F.eventually { weakScope == nil && weakSlots == nil })
        await hosts.stopAll()
    }
}

/// The scope's provider-list watch (#235): what reaches `onProviders`, and each connection's first list as a baseline.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostScopeProvidersTests {
    typealias F = HostFixtures
    nonisolated static let host = HostID(rawValue: "this-mac")
    nonisolated static let codex = ProviderID("codex")
    static let claude = ProviderInfo(id: .claude, displayName: "Claude", available: true)
    static let codexUp = ProviderInfo(id: codex, displayName: "Codex", available: true)
    static let codexDown = ProviderInfo(id: codex, displayName: "Codex", available: false, unavailableReason: "codex not found")
    nonisolated static let project = Project(
        id: ProjectID(host: host, local: "p"), name: "demo", path: "/p", isGitRepository: false, defaultProvider: codex)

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
        /// `reset` before a connection's first list, then each list, in order.
        var calls: [String] = []
        var lists: [[ProviderInfo]] = []
    }

    static func watch(_ scope: HostScope) -> Recorder {
        let recorder = Recorder()
        scope.onProviders = { ref, list, projects, _ in
            #expect(ref == .local)
            #expect(projects == [Self.project])
            recorder.lists.append(list)
            recorder.calls.append("list")
        }
        scope.onProvidersReset = { _ in recorder.calls.append("reset") }
        return recorder
    }

    /// A started scope reports the Welcome's list and every `providers` event; `stop()` ends the watch.
    @Test func aStartedScopeReportsEveryProviderListUntilStopped() async throws {
        let link = ProvidersLink(providers: [Self.claude, Self.codexUp])
        let hosts = F.hosts(local: SequenceConnector([link]))
        let scope = HostScope(connection: hosts.local!, isUITesting: false, viewing: { [] })
        let recorder = Self.watch(scope)
        hosts.local!.store.start()
        scope.start()
        #expect(await F.eventually { recorder.lists == [[Self.claude, Self.codexUp]] })
        #expect(recorder.calls == ["reset", "list"])

        link.send(.providersUpdated([Self.claude, Self.codexDown]))
        #expect(await F.eventually { recorder.lists.count == 2 })
        #expect(recorder.lists.last == [Self.claude, Self.codexDown])
        #expect(recorder.calls == ["reset", "list", "list"])

        scope.stop()
        link.send(.providersUpdated([Self.claude, Self.codexUp]))
        #expect(await F.eventually { hosts.local!.store.lastSeq == 2 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(recorder.lists.count == 2)
        await hosts.stopAll()
    }

    /// A restarted daemon's first list is a new baseline: a reset comes before it, and none while disconnected.
    @Test func eachConnectionsFirstListComesAfterAReset() async throws {
        let first = ProvidersLink(providers: [Self.claude, Self.codexUp])
        let second = ProvidersLink(providers: [Self.claude, Self.codexDown])
        let connector = SequenceConnector([first, second])
        let registry = HostRegistry(file: F.directory().appending(path: "hosts.json"), secrets: InMemorySecretStore())
        let hosts = HostsStore(
            local: connector, onLocalVersionMismatch: nil, registry: registry,
            backoff: Backoff(initial: .milliseconds(10), maximum: .milliseconds(10))
        ) { _, _ in F.NeverConnects() }
        let scope = HostScope(connection: hosts.local!, isUITesting: false, viewing: { [] })
        let recorder = Self.watch(scope)
        hosts.local!.store.start()
        scope.start()
        #expect(await F.eventually { recorder.calls == ["reset", "list"] })

        first.drop()
        #expect(await F.eventually { !HostScope.isConnected(hosts.local!.store.connection) })
        connector.allowNext()
        #expect(await F.eventually { recorder.calls == ["reset", "list", "reset", "list"] })
        #expect(recorder.lists.last == [Self.claude, Self.codexDown])
        scope.stop()
        await hosts.stopAll()
    }
}
