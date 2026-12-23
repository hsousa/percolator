import Foundation
import Observation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// How narrowly the store's session reads are invalidated: a reader of one session, of the counts or of the sidebar's
/// rows must not re-run for a change that doesn't alter what it read.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreObservationTests {
    private final class Changes: Sendable {
        let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
    }

    /// Runs `read` under observation; the result counts how often it was invalidated (once at most, like the tracker).
    private func track(_ read: @MainActor () -> Void) -> Changes {
        let changes = Changes()
        withObservationTracking { read() } onChange: { changes.count.withLock { $0 += 1 } }
        return changes
    }

    private struct Harness {
        let store: DaemonStore
        let link: ScriptedLink
        var seq: UInt64
    }

    private func connected(projects: [Project], sessions: [Session], sidebar: SidebarLayout? = nil) async -> Harness {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: projects, sessions: sessions, seq: 1, sidebar: sidebar))
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return Harness(store: store, link: link, seq: 1)
    }

    private func upsert(_ harness: inout Harness, _ session: Session) async {
        harness.seq += 1
        harness.link.emit(harness.seq, .sessionUpserted(session))
        let seq = harness.seq
        let store = harness.store
        await waitUntil { store.lastSeq == seq }
    }

    private static let project = Fixtures.project()
    private static let a = Fixtures.session("a", in: project, activity: 1)
    private static let b = Fixtures.session("b", in: project, activity: 2)

    private func readSidebar(_ store: DaemonStore) { _ = store.sidebarSessions }

    @Test(.timeLimit(.minutes(1)))
    func archivingAndRestoringReachTheSidebarButAnArchivedSessionsChangesDoNot() async {
        var h = await connected(projects: [Self.project], sessions: [Self.a, Self.b])
        let store = h.store
        var archived = Self.b
        archived.status = .archived
        let onArchive = track { readSidebar(store) }
        await upsert(&h, archived)
        #expect(onArchive.value == 1)
        // The sidebar no longer lists it: a rename or activity change of the archived session leaves the rows alone.
        let onArchivedEdit = track { readSidebar(store) }
        archived.name = "renamed"
        archived.lastActivityAt = Date(timeIntervalSince1970: 50)
        await upsert(&h, archived)
        #expect(onArchivedEdit.value == 0)
        let onRestore = track { readSidebar(store) }
        archived.status = .idle
        await upsert(&h, archived)
        #expect(onRestore.value == 1)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aBareActivityChangeReachesOnlyThatSessionsReader() async {
        var h = await connected(projects: [Self.project], sessions: [Self.a, Self.b])
        let store = h.store
        let readA = track { _ = store.session(Self.a.id) }
        let readB = track { _ = store.session(Self.b.id) }
        let counts = track { _ = store.attention }
        let rows = track { readSidebar(store) }
        var later = Self.b
        later.lastActivityAt = Date(timeIntervalSince1970: 9)
        await upsert(&h, later)
        #expect(readA.value == 0)
        #expect(readB.value == 1)
        #expect(counts.value == 0)
        #expect(rows.value == 0)
        #expect(store.session(Self.b.id)?.lastActivityAt == later.lastActivityAt)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anActivityChangeReachesTheSidebarOnlyUnderRecentActivity() async {
        var h = await connected(projects: [Self.project], sessions: [Self.a, Self.b], sidebar: SidebarLayout(sessionSort: .recentActivity))
        let store = h.store
        // A tick that keeps the order still wakes it: the rows carry the activity in this mode.
        let rows = track { readSidebar(store) }
        var later = Self.b
        later.lastActivityAt = Date(timeIntervalSince1970: 5)
        await upsert(&h, later)
        #expect(rows.value == 1)
        let reorder = track { readSidebar(store) }
        var first = Self.a
        first.lastActivityAt = Date(timeIntervalSince1970: 9)
        await upsert(&h, first)
        #expect(reorder.value == 1)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aDisplayedFieldChangeReachesTheSidebar() async {
        var h = await connected(projects: [Self.project], sessions: [Self.a, Self.b])
        let store = h.store
        let edits: [(inout Session) -> Void] = [
            { $0.name = "renamed" },
            { $0.agents[0].unread = true },
            { $0.status = .stopped },
            { $0.agents[0].pendingRequest = PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash") },
            { $0.agents[0].turnStartedAt = Date(timeIntervalSince1970: 7) },
            { $0.git = GitSummary(branch: "main", additions: 3) }
        ]
        for edit in edits {
            let rows = track { readSidebar(store) }
            var changed = store.session(Self.a.id) ?? Self.a
            edit(&changed)
            await upsert(&h, changed)
            #expect(rows.value == 1)
        }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStatusChangeThatMovesTheCountsReachesCountsAndItsOwnReaderOnly() async {
        var h = await connected(projects: [Self.project], sessions: [Self.a, Self.b])
        let store = h.store
        #expect(store.attention == AttentionCounts(running: 0, waiting: 0))
        let readA = track { _ = store.session(Self.a.id) }
        let readB = track { _ = store.session(Self.b.id) }
        let counts = track { _ = store.attention }
        var running = Self.b
        running.status = .running
        await upsert(&h, running)
        #expect(counts.value == 1)
        #expect(readB.value == 1)
        #expect(readA.value == 0)
        #expect(store.attention == AttentionCounts(running: 1, waiting: 0))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anIdenticalUpsertFiresNothing() async {
        var h = await connected(projects: [Self.project], sessions: [Self.a, Self.b])
        let store = h.store
        let readA = track { _ = store.session(Self.a.id) }
        let counts = track { _ = store.attention }
        let rows = track { readSidebar(store) }
        let whole = track { _ = store.sessionsByID }
        await upsert(&h, Self.a)
        #expect(readA.value == 0)
        #expect(counts.value == 0)
        #expect(rows.value == 0)
        #expect(whole.value == 0)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func addingASessionFiresItsKeyTheSidebarAndTheWholeDictionary() async {
        var h = await connected(projects: [Self.project], sessions: [Self.a])
        let store = h.store
        let readB = track { _ = store.session(Self.b.id) }
        let readA = track { _ = store.session(Self.a.id) }
        let rows = track { readSidebar(store) }
        let whole = track { _ = store.sessionsByID }
        await upsert(&h, Self.b)
        #expect(readB.value == 1)
        #expect(readA.value == 0)
        #expect(rows.value == 1)
        #expect(whole.value == 1)
        #expect(store.session(Self.b.id) == Self.b)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theWholeDictionaryFiresOnEveryRealChange() async {
        var h = await connected(projects: [Self.project], sessions: [Self.a, Self.b])
        let store = h.store
        let whole = track { _ = store.sessionsByID }
        let all = track { _ = store.sessions }
        var later = Self.b
        later.lastActivityAt = Date(timeIntervalSince1970: 9)
        await upsert(&h, later)
        #expect(whole.value == 1)
        #expect(all.value == 1)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aWelcomeFiresChangedAndRemovedIdsAndLeavesTheRestAlone() async {
        let c = Fixtures.session("c", in: Self.project)
        let d = Fixtures.session("d", in: Self.project)
        var changedB = Self.b
        changedB.name = "b2"
        let first = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.a, Self.b, c], seq: 3))
        let second = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.a, changedB, d], seq: 9))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }

        let readA = track { _ = store.session(Self.a.id) }
        let readB = track { _ = store.session(Self.b.id) }
        let readC = track { _ = store.session(c.id) }
        let readD = track { _ = store.session(d.id) }
        let whole = track { _ = store.sessionsByID }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 9 }
        #expect(readA.value == 0)
        #expect(readB.value == 1)
        #expect(readC.value == 1)
        #expect(readD.value == 1)
        #expect(whole.value == 1)
        #expect(store.session(c.id) == nil)
        #expect(store.session(d.id) == d)
        #expect(store.attention == AttentionCounts(running: 0, waiting: 0))
        await store.stop()
    }

    /// Connects, drops the link and reconnects to a second welcome; the trackers are installed while reconnecting.
    private func reconnecting(first: [Session], second: [Session], track install: (DaemonStore) -> [Changes]) async -> (DaemonStore, [Changes]) {
        let one = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: first, seq: 3))
        let two = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: second, seq: 9))
        let connector = ScriptedConnector()
        connector.enqueue(one)
        connector.enqueue(two)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        one.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        let trackers = install(store)
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") && store.lastSeq == 9 }
        return (store, trackers)
    }

    @Test(.timeLimit(.minutes(1)))
    func aWelcomeThatChangesWhatTheSidebarShowsFiresIt() async {
        var renamed = Self.a
        renamed.name = "renamed"
        let c = Fixtures.session("c", in: Self.project)
        let cases: [(first: [Session], second: [Session])] = [
            ([Self.a], [Self.a, Self.b]),
            ([Self.a, Self.b], [Self.a]),
            ([Self.a, Self.b], [renamed, Self.b]),
            ([Self.a, Self.b], [Self.a, c])
        ]
        for scenario in cases {
            let (store, trackers) = await reconnecting(first: scenario.first, second: scenario.second) { store in
                [track { readSidebar(store) }]
            }
            #expect(trackers[0].value == 1)
            await store.stop()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aWelcomeWithIdenticalSessionsFiresNothing() async {
        let (store, trackers) = await reconnecting(first: [Self.a, Self.b], second: [Self.a, Self.b]) { store in
            [track { readSidebar(store) }, track { _ = store.sessionsByID }, track { _ = store.session(Self.a.id) }, track { _ = store.attention }]
        }
        for tracker in trackers { #expect(tracker.value == 0) }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aProjectChangeWithUnchangedSessionsFiresProjectsNotTheSidebarSessions() async {
        var h = await connected(projects: [Self.project], sessions: [Self.a, Self.b])
        let store = h.store
        let projects = track { _ = store.projects }
        let rows = track { readSidebar(store) }
        let whole = track { _ = store.sessionsByID }
        var renamed = Self.project
        renamed.name = "renamed"
        h.seq += 1
        h.link.emit(h.seq, .projectUpserted(renamed))
        let seq = h.seq
        await waitUntil { store.lastSeq == seq }
        #expect(projects.value == 1)
        #expect(rows.value == 0)
        #expect(whole.value == 0)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aLimitThatTogglesTheBadgeReachesTheSidebar() async {
        var h = await connected(projects: [Self.project], sessions: [Self.a, Self.b])
        let store = h.store
        let rows = track { readSidebar(store) }
        var limited = Self.a
        limited.agents[0].limit = AgentLimit(kind: .session)
        await upsert(&h, limited)
        #expect(rows.value == 1)
        let cleared = track { readSidebar(store) }
        await upsert(&h, Self.a)
        #expect(cleared.value == 1)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func createSessionFiresTheNewSessionsKeyTheDictionaryAndTheSidebar() async throws {
        let created = Fixtures.session("created", in: Self.project)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.a], seq: 1)) { request in
            if case .sessionCreate = request { return .sessionCreated(SessionCreated(session: created)) }
            return .accepted
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        let readNew = track { _ = store.session(created.id) }
        let readA = track { _ = store.session(Self.a.id) }
        let whole = track { _ = store.sessionsByID }
        let rows = track { readSidebar(store) }
        _ = try await store.createSession(projectID: Self.project.id, name: "created", workspace: .root)
        #expect(readNew.value == 1)
        #expect(readA.value == 0)
        #expect(whole.value == 1)
        #expect(rows.value == 1)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func setAgentAccountFiresThatSessionsKeyAndTheDictionary() async throws {
        let pinned: Session = {
            var session = Self.a
            session.agents[0].accountID = "work"
            return session
        }()
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: [Self.a, Self.b], seq: 1)) { request in
            if case .sessionSetAccount = request { return .session(pinned) }
            return .accepted
        }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        let readA = track { _ = store.session(Self.a.id) }
        let readB = track { _ = store.session(Self.b.id) }
        let whole = track { _ = store.sessionsByID }
        let rows = track { readSidebar(store) }
        try await store.setAgentAccount(Self.a.agents[0].id, in: Self.a.id, accountID: "work")
        #expect(readA.value == 1)
        #expect(readB.value == 0)
        #expect(whole.value == 1)
        #expect(rows.value == 0)
        #expect(store.session(Self.a.id)?.agents[0].accountID == "work")
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func countsAfterAWelcomeCountOnlyLiveSessions() async {
        let running = Fixtures.session("r", in: Self.project, status: .running)
        let waiting = Fixtures.session("w", in: Self.project, status: .waiting)
        let archived = Fixtures.session("x", in: Self.project, status: .archived)
        let h = await connected(projects: [Self.project], sessions: [running, waiting, archived])
        #expect(h.store.attention == AttentionCounts(running: 1, waiting: 1))
        await h.store.stop()
    }
}
