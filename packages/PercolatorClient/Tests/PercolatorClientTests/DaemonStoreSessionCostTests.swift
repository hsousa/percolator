import Foundation
import Observation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The session write path costs the changed session, not the fleet (#627): an upsert diffs one session, and the cached
/// order, counts and lookups stay what a full recomputation would give.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreSessionCostTests {
    private final class Changes: Sendable {
        let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
    }

    private func track(_ read: @MainActor () -> Void) -> Changes {
        let changes = Changes()
        withObservationTracking { read() } onChange: { changes.count.withLock { $0 += 1 } }
        return changes
    }

    private static let project = Fixtures.project()

    private struct Harness {
        let store: DaemonStore
        let link: ScriptedLink
        var seq: UInt64

        mutating func emit(_ event: Event) async {
            seq += 1
            link.emit(seq, event)
            let seq = seq
            let store = store
            await waitUntil { store.lastSeq == seq }
        }
    }

    private func connected(projects: [Project] = [project], sessions: [Session], providers: [ProviderInfo] = []) async -> Harness {
        var welcome = Fixtures.welcome(projects: projects, sessions: sessions, seq: 1)
        welcome.snapshot.providers = providers
        let link = ScriptedLink(welcome: welcome)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return Harness(store: store, link: link, seq: 1)
    }

    private static func fleet(_ count: Int) -> [Session] {
        (0..<count).map { Fixtures.session("s\($0)", in: project, created: TimeInterval($0), activity: TimeInterval($0)) }
    }

    private static func byCreation(_ sessions: some Sequence<Session>) -> [Session] {
        sessions.sorted { $0.createdAt == $1.createdAt ? $0.id.description < $1.id.description : $0.createdAt < $1.createdAt }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [10, 200])
    func anUpsertDiffsOnlyTheChangedSession(count: Int) async {
        let sessions = Self.fleet(count)
        var h = await connected(sessions: sessions)
        let before = h.store.sessionsDiffed
        var renamed = sessions[count / 2]
        renamed.name = "renamed"
        await h.emit(.sessionUpserted(renamed))
        #expect(h.store.sessionsDiffed - before == 1)
        #expect(h.store.session(renamed.id) == renamed)
        await h.store.stop()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [10, 200])
    func aTabStateDiffsOnlyItsSession(count: Int) async {
        var sessions = Self.fleet(count)
        let tab = BrowserTabID(host: Fixtures.host, local: "t")
        sessions[0].browserTabs = [BrowserTab(id: tab, url: "https://a.test/")]
        var h = await connected(sessions: sessions)
        let before = h.store.sessionsDiffed
        await h.emit(.browserTabState(BrowserTabState(sessionID: sessions[0].id, tab: BrowserTab(id: tab, url: "https://b.test/"))))
        #expect(h.store.sessionsDiffed - before == 1)
        #expect(h.store.session(sessions[0].id)?.browserTabs?.first?.url == "https://b.test/")
        await h.store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aContextUsageOnlyUpsertDoesNotWakeTheSidebar() async {
        let sessions = Self.fleet(3)
        var h = await connected(sessions: sessions)
        let store = h.store
        let rows = track { _ = store.sidebarSessions }
        let own = track { _ = store.session(sessions[1].id) }
        let whole = track { _ = store.sessionsByID }
        let counts = track { _ = store.attention }
        var used = sessions[1]
        used.agents[0].context = ContextUsage(usedTokens: 1200, windowTokens: 200_000)
        await h.emit(.sessionUpserted(used))
        #expect(rows.value == 0)
        #expect(own.value == 1)
        #expect(whole.value == 1)
        #expect(counts.value == 0)
        #expect(store.session(used.id)?.agents[0].context?.usedTokens == 1200)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theCachedOrderMatchesAFullSortThroughInsertsMovesAndRemovals() async {
        let other = Fixtures.project("other")
        var sessions = Self.fleet(6)
        // Two sessions created at the same instant: ordered by id.
        sessions.append(Fixtures.session("tie", in: Self.project, created: 2))
        var h = await connected(projects: [Self.project, other], sessions: sessions)
        let store = h.store
        #expect(store.sessions == Self.byCreation(sessions))
        #expect(store.sidebarSessions == store.sessions)
        var mirror = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })

        var moved = sessions[0]
        moved.createdAt = Date(timeIntervalSince1970: 100)
        var early = Fixtures.session("early", in: other, created: -5)
        let late = Fixtures.session("late", in: other, created: 50)
        let middle = Fixtures.session("middle", in: Self.project, created: 3)
        var renamed = sessions[3]
        renamed.name = "renamed"
        for session in [moved, early, late, middle, renamed] {
            await h.emit(.sessionUpserted(session))
            mirror[session.id] = session
            #expect(store.sessions == Self.byCreation(mirror.values))
        }
        early.createdAt = Date(timeIntervalSince1970: 2)
        await h.emit(.sessionUpserted(early))
        mirror[early.id] = early
        #expect(store.sessions == Self.byCreation(mirror.values))

        await h.emit(.projectRemoved(ProjectRemoved(projectID: other.id)))
        mirror = mirror.filter { $0.value.projectID != other.id }
        #expect(store.sessions == Self.byCreation(mirror.values))
        #expect(store.sidebarSessions == store.sessions)
        #expect(store.sessionsByID == mirror)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func countsFollowStatusArchiveAndRemoval() async {
        let other = Fixtures.project("other")
        let running = Fixtures.session("r", in: Self.project, status: .running)
        let waiting = Fixtures.session("w", in: other, status: .waiting)
        let idle = Fixtures.session("i", in: Self.project)
        var h = await connected(projects: [Self.project, other], sessions: [running, waiting, idle])
        let store = h.store
        #expect(store.attention == AttentionCounts(running: 1, waiting: 1))
        var started = idle
        started.status = .running
        await h.emit(.sessionUpserted(started))
        #expect(store.attention == AttentionCounts(running: 2, waiting: 1))
        var archived = running
        archived.status = .archived
        await h.emit(.sessionUpserted(archived))
        #expect(store.attention == AttentionCounts(running: 1, waiting: 1))
        var nowWaiting = started
        nowWaiting.status = .waiting
        await h.emit(.sessionUpserted(nowWaiting))
        #expect(store.attention == AttentionCounts(running: 0, waiting: 2))
        await h.emit(.projectRemoved(ProjectRemoved(projectID: other.id)))
        #expect(store.attention == AttentionCounts(running: 0, waiting: 1))
        #expect(store.attention == AttentionCounts(sessions: store.sessionsByID.values))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func providerLookupsFollowTheListAndMissUnknownIDs() async {
        let codex = ProviderID("codex")
        let claude = ProviderInfo(id: .claude, displayName: "Claude", available: true)
        var h = await connected(sessions: [], providers: [claude])
        let store = h.store
        #expect(store.providerInfo(for: nil) == claude)
        #expect(store.settingsProvider(for: .claude) == claude)
        #expect(store.providerInfo(for: codex) == .unknown(codex))
        #expect(store.settingsProvider(for: codex) == nil)
        let listed = ProviderInfo(id: codex, displayName: "Codex", available: false)
        await h.emit(.providersUpdated([listed]))
        #expect(store.providerInfo(for: codex) == listed)
        #expect(store.settingsProvider(for: .claude) == nil)
        #expect(store.providerInfo(for: .claude) == .unknown(.claude))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func projectLookupFollowsUpsertsAndRemovals() async {
        let other = Fixtures.project("other")
        var h = await connected(sessions: [])
        let store = h.store
        #expect(store.project(Self.project.id) == Self.project)
        #expect(store.project(other.id) == nil)
        await h.emit(.projectUpserted(other))
        #expect(store.project(other.id) == other)
        var renamed = Self.project
        renamed.name = "renamed"
        await h.emit(.projectUpserted(renamed))
        #expect(store.project(Self.project.id)?.name == "renamed")
        await h.emit(.projectRemoved(ProjectRemoved(projectID: other.id)))
        #expect(store.project(other.id) == nil)
        await store.stop()
    }
}
