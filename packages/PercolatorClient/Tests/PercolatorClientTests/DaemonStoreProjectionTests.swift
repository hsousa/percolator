import Foundation
import Observation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Narrow session reads (#636): each wakes its readers only when its own value changes, and always equals what a full
/// recomputation over `sessionsByID` gives.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreProjectionTests {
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
    private static let codex = ProviderID("codex")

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

    private func connected(projects: [Project] = [project], sessions: [Session]) async -> Harness {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: projects, sessions: sessions, seq: 1))
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return Harness(store: store, link: link, seq: 1)
    }

    /// Every narrow read against the same value computed from the whole dictionary.
    private func expectMatchesFullRecomputation(_ store: DaemonStore, sourceLocation: SourceLocation = #_sourceLocation) {
        let all = store.sessionsByID
        let live = all.values.filter { $0.status != .archived }
        #expect(store.sessionIDs == Set(all.keys), sourceLocation: sourceLocation)
        #expect(store.liveSessionCount == live.count, sourceLocation: sourceLocation)
        #expect(store.agentIDs == Set(all.values.flatMap(\.ownedAgents).map(\.id)), sourceLocation: sourceLocation)
        for agent in all.values.flatMap(\.ownedAgents) {
            #expect(store.provider(ofAgent: agent.id) == agent.resolvedProvider, sourceLocation: sourceLocation)
        }
        #expect(store.sessionBadges == Dictionary(uniqueKeysWithValues: live.map { ($0.id, SessionBadgeFacts($0)) }), sourceLocation: sourceLocation)
        #expect(store.notificationFacts == all.mapValues(SessionNotificationFacts.init), sourceLocation: sourceLocation)
        #expect(store.needsYouCount == live.count { $0.firstPendingRequest != nil }, sourceLocation: sourceLocation)
        #expect(Set(store.archivedSessions.map(\.id)) == Set(all.values.filter { $0.status == .archived }.map(\.id)), sourceLocation: sourceLocation)
        #expect(store.archivedSessions.allSatisfy { all[$0.id] == $0 }, sourceLocation: sourceLocation)
        #expect(store.archivedSessionProjects == all.filter { $0.value.status == .archived }.mapValues(\.projectID), sourceLocation: sourceLocation)
        #expect(store.sessionNames == all.mapValues(SessionNameFacts.init), sourceLocation: sourceLocation)
        for project in Set(all.values.map(\.projectID)) {
            let roots = Set(all.values.filter { $0.projectID == project && $0.workspace == .root }.map(\.id))
            #expect(store.rootSessionIDs(in: project) == roots, sourceLocation: sourceLocation)
        }
    }

    /// #1381: what a window follows to leave a session archived elsewhere wakes on an archive or restore only, never on an
    /// archived session's edits; `isLive` follows the same status.
    @Test(.timeLimit(.minutes(1)))
    func archivedSessionProjectsWakeOnlyOnArchiveOrRestore() async {
        let live = Fixtures.session("live", in: Self.project)
        var h = await connected(sessions: [live])
        let store = h.store
        #expect(store.archivedSessionProjects.isEmpty)
        #expect(store.isLive(.session(live.id)) && store.isLive(.project(Self.project.id)))
        #expect(!store.isLive(.session(live.id), archived: live.id))

        var archived = track { _ = store.archivedSessionProjects }
        var gone = live
        gone.status = .archived
        await h.emit(.sessionUpserted(gone))
        #expect(archived.value == 1)
        #expect(store.archivedSessionProjects == [live.id: Self.project.id])
        #expect(!store.isLive(.session(live.id)))

        archived = track { _ = store.archivedSessionProjects }
        gone.name = "renamed"
        gone.agents[0].unread = true
        await h.emit(.sessionUpserted(gone))
        #expect(archived.value == 0, "an archived session's edits leave the archived projects alone")

        archived = track { _ = store.archivedSessionProjects }
        var restored = gone
        restored.status = .idle
        await h.emit(.sessionUpserted(restored))
        #expect(archived.value == 1)
        #expect(store.archivedSessionProjects.isEmpty)
        expectMatchesFullRecomputation(store)
        await store.stop()
    }

    /// #893: the Disk section's root sessions wake only on a root session coming or going, never on another change.
    @Test(.timeLimit(.minutes(1)))
    func rootSessionIDsWakeOnlyWhenARootSessionComesOrGoes() async {
        let root = Fixtures.session("root", in: Self.project)
        let worktree = Fixtures.session(
            "wt", in: Self.project, workspace: .worktree(path: "/w/wt", branch: "b", baseRef: nil, owned: true)
        )
        var h = await connected(sessions: [root, worktree])
        let store = h.store
        #expect(store.rootSessionIDs(in: Self.project.id) == [root.id])

        var roots = track { _ = store.rootSessionIDs(in: Self.project.id) }
        var busy = root
        busy.status = .running
        busy.agents[0].unread = true
        await h.emit(.sessionUpserted(busy))
        var renamed = worktree
        renamed.name = "renamed"
        await h.emit(.sessionUpserted(renamed))
        #expect(roots.value == 0, "a status, unread mark or another session's rename leaves the root sessions alone")

        roots = track { _ = store.rootSessionIDs(in: Self.project.id) }
        let second = Fixtures.session("second", in: Self.project)
        await h.emit(.sessionUpserted(second))
        #expect(roots.value == 1)
        #expect(store.rootSessionIDs(in: Self.project.id) == [root.id, second.id])

        roots = track { _ = store.rootSessionIDs(in: Self.project.id) }
        await h.emit(.sessionRemoved(SessionRemoved(sessionID: second.id, projectID: Self.project.id)))
        #expect(roots.value == 1)
        #expect(store.rootSessionIDs(in: Self.project.id) == [root.id])
        expectMatchesFullRecomputation(store)
        await store.stop()
    }

    /// #233: names and pending names wake `sessionNames` readers; nothing else does.
    @Test(.timeLimit(.minutes(1)))
    func sessionNamesWakeOnlyOnANameOrItsPendingMark() async {
        var pending = Fixtures.session("a", in: Self.project)
        pending.namePending = true
        var h = await connected(sessions: [pending, Fixtures.session("b", in: Self.project)])
        let store = h.store
        #expect(store.sessionNames[pending.id] == SessionNameFacts(name: pending.name, pending: true))

        var names = track { _ = store.sessionNames }
        var unread = pending
        unread.agents[0].unread = true
        await h.emit(.sessionUpserted(unread))
        #expect(names.value == 0, "unread leaves names alone")

        names = track { _ = store.sessionNames }
        var named = unread
        named.name = "Fix login"
        named.namePending = false
        await h.emit(.sessionUpserted(named))
        #expect(names.value == 1)
        #expect(store.sessionNames[pending.id] == SessionNameFacts(name: "Fix login", pending: false))

        names = track { _ = store.sessionNames }
        await h.emit(.sessionRemoved(SessionRemoved(sessionID: named.id, projectID: Self.project.id)))
        #expect(names.value == 1)
        #expect(store.sessionNames[pending.id] == nil)
        expectMatchesFullRecomputation(store)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aContextUsageOnlyUpsertWakesOnlyReadersOfThatSession() async {
        var archived = Fixtures.session("old", in: Self.project, status: .archived)
        archived.name = "old"
        let sessions = [Fixtures.session("a", in: Self.project), Fixtures.session("b", in: Self.project), archived]
        var h = await connected(sessions: sessions)
        let store = h.store
        let own = track { _ = store.session(sessions[1].id) }
        let other = track { _ = store.session(sessions[0].id) }
        let ids = track { _ = store.sessionIDs }
        let live = track { _ = store.liveSessionCount }
        let agents = track { _ = store.agentIDs }
        let provider = track { _ = store.provider(ofAgent: sessions[1].agents[0].id) }
        let badges = track { _ = store.sessionBadges }
        let notifications = track { _ = store.notificationFacts }
        let history = track { _ = store.archivedSessions }
        var used = sessions[1]
        used.agents[0].context = ContextUsage(usedTokens: 1200, windowTokens: 200_000)
        await h.emit(.sessionUpserted(used))
        #expect(own.value == 1)
        #expect(other.value == 0)
        #expect(ids.value == 0)
        #expect(live.value == 0)
        #expect(agents.value == 0)
        #expect(provider.value == 0)
        #expect(badges.value == 0)
        #expect(notifications.value == 0)
        #expect(history.value == 0)
        expectMatchesFullRecomputation(store)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func eachReadWakesOnItsOwnChange() async {
        let sessions = [Fixtures.session("a", in: Self.project), Fixtures.session("b", in: Self.project)]
        var h = await connected(sessions: sessions)
        let store = h.store

        // A new session: membership, live count, agents, badges, notifications; not the history.
        var ids = track { _ = store.sessionIDs }
        var live = track { _ = store.liveSessionCount }
        var agents = track { _ = store.agentIDs }
        var history = track { _ = store.archivedSessions }
        await h.emit(.sessionUpserted(Fixtures.session("c", in: Self.project)))
        #expect(ids.value == 1)
        #expect(live.value == 1)
        #expect(agents.value == 1)
        #expect(history.value == 0)

        // Unread: badges and notifications only.
        ids = track { _ = store.sessionIDs }
        var badges = track { _ = store.sessionBadges }
        var notifications = track { _ = store.notificationFacts }
        var unread = sessions[0]
        unread.agents[0].unread = true
        await h.emit(.sessionUpserted(unread))
        #expect(ids.value == 0)
        #expect(badges.value == 1)
        #expect(notifications.value == 1)

        // A provider switch: the agent reads only.
        agents = track { _ = store.agentIDs }
        badges = track { _ = store.sessionBadges }
        var switched = sessions[1]
        switched.agents[0].provider = Self.codex
        await h.emit(.sessionUpserted(switched))
        #expect(agents.value == 1)
        #expect(badges.value == 0)
        #expect(store.provider(ofAgent: switched.agents[0].id) == Self.codex)

        // Archive: live count, badges and history; membership stays.
        ids = track { _ = store.sessionIDs }
        live = track { _ = store.liveSessionCount }
        history = track { _ = store.archivedSessions }
        notifications = track { _ = store.notificationFacts }
        var gone = switched
        gone.status = .archived
        await h.emit(.sessionUpserted(gone))
        #expect(ids.value == 0)
        #expect(live.value == 1)
        #expect(history.value == 1)
        #expect(notifications.value == 0)
        #expect(store.liveSessionCount == 2)
        expectMatchesFullRecomputation(store)
        await store.stop()
    }

    /// ADR 0056: a closed agent can come back, so what the clients keep by agent (uploads, drafts, layouts) stays.
    @Test(.timeLimit(.minutes(1)))
    func aClosedAgentIsStillOneOfTheHosts() async {
        let session = Fixtures.session("a", in: Self.project)
        var h = await connected(sessions: [session])
        let store = h.store
        let agents = track { _ = store.agentIDs }
        var closed = session
        closed.closedAgents = closed.agents
        closed.agents = []
        await h.emit(.sessionUpserted(closed))
        #expect(store.agentIDs == [session.agents[0].id])
        #expect(store.provider(ofAgent: session.agents[0].id) == session.agents[0].resolvedProvider)
        #expect(agents.value == 0, "nothing to drop")
        expectMatchesFullRecomputation(store)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func readsFollowApprovalsLimitsAgentsAndRemovals() async {
        let other = Fixtures.project("other")
        let sessions = [Fixtures.session("a", in: Self.project), Fixtures.session("b", in: other)]
        var h = await connected(projects: [Self.project, other], sessions: sessions)
        let store = h.store
        expectMatchesFullRecomputation(store)

        var waiting = sessions[0]
        waiting.status = .waiting
        waiting.agents[0].pendingRequest = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash")
        await h.emit(.sessionUpserted(waiting))
        #expect(store.notificationFacts[waiting.id]?.agents.first?.pendingRequestID == "r1")
        expectMatchesFullRecomputation(store)

        var limited = sessions[1]
        limited.agents[0].limit = AgentLimit(kind: .session, resetsAt: Date().addingTimeInterval(3600))
        var second = limited.agents[0]
        second.id = AgentID(host: Fixtures.host, local: "a-b2")
        second.provider = Self.codex
        limited.agents.append(second)
        await h.emit(.sessionUpserted(limited))
        #expect(store.sessionBadges[limited.id]?.badge(at: Date()) == .limited)
        #expect(store.provider(ofAgent: second.id) == Self.codex)
        // #926: the Tasks entries follow the agent's provider (Codex, unreported here: none; Claude: built in).
        #expect(!store.offersTasks(for: second.id))
        #expect(store.offersTasks(for: limited.agents[0].id))
        expectMatchesFullRecomputation(store)

        var archived = Fixtures.session("old", in: other, status: .archived)
        archived.name = "old"
        await h.emit(.sessionUpserted(archived))
        expectMatchesFullRecomputation(store)

        await h.emit(.projectRemoved(ProjectRemoved(projectID: other.id)))
        #expect(store.provider(ofAgent: second.id) == nil)
        // An agent not mirrored (yet): offered, no flash of a missing entry.
        #expect(store.offersTasks(for: second.id))
        #expect(store.archivedSessions.isEmpty)
        expectMatchesFullRecomputation(store)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aReplacementSnapshotRebuildsEveryRead() async {
        let sessions = [Fixtures.session("a", in: Self.project), Fixtures.session("b", in: Self.project, status: .archived)]
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], sessions: sessions, seq: 1))
        var next = sessions[1]
        next.status = .idle
        let replacement = ScriptedLink(welcome: Fixtures.welcome(
            projects: [Self.project], sessions: [next, Fixtures.session("c", in: Self.project, status: .waiting)], seq: 1))
        let connector = ScriptedConnector()
        connector.enqueue(link)
        connector.enqueue(replacement)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        expectMatchesFullRecomputation(store)
        link.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        let replaced: Set = [next.id, SessionID(host: Fixtures.host, local: "s-c")]
        await waitUntil { store.sessionIDs == replaced }
        #expect(store.liveSessionCount == 2)
        #expect(store.archivedSessions.isEmpty)
        expectMatchesFullRecomputation(store)
        await store.stop()
    }

    /// #1129: the phone's badge share for this host, as the daemon counts it (a pending request on a
    /// live session); wakes only when that changes.
    @Test(.timeLimit(.minutes(1)))
    func needsYouCountFollowsPendingRequestsAndSiteApprovals() async {
        let sessions = [Fixtures.session("a", in: Self.project), Fixtures.session("b", in: Self.project)]
        var h = await connected(sessions: sessions)
        let store = h.store
        #expect(store.needsYouCount == 0)

        var waiting = sessions[0]
        waiting.status = .waiting
        waiting.agents[0].pendingRequest = PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash")
        var changes = track { _ = store.needsYouCount }
        await h.emit(.sessionUpserted(waiting))
        #expect(changes.value == 1)
        #expect(store.needsYouCount == 1)

        // An unrelated change (a rename) doesn't wake it.
        changes = track { _ = store.needsYouCount }
        var renamed = sessions[1]
        renamed.name = "renamed"
        await h.emit(.sessionUpserted(renamed))
        #expect(changes.value == 0)

        // A site approval from an older daemon counts for nothing.
        await h.emit(.browserApprovalRequested(BrowserApprovalRequest(id: "q1", sessionID: sessions[1].id, project: "/p", site: "a.dev")))
        #expect(store.needsYouCount == 1)
        expectMatchesFullRecomputation(store)

        // Archived: no longer counted.
        var archived = waiting
        archived.status = .archived
        await h.emit(.sessionUpserted(archived))
        #expect(store.needsYouCount == 0)
        await h.emit(.browserApprovalResolved("q1"))
        #expect(store.needsYouCount == 0)
        expectMatchesFullRecomputation(store)
        await store.stop()
    }

    @Test func badgeFactsReadTheFirstActiveLimitAtReadTime() {
        var session = Fixtures.session("a", in: Self.project)
        let now = Date(timeIntervalSince1970: 1000)
        session.agents[0].limit = AgentLimit(kind: .session, resetsAt: now.addingTimeInterval(60))
        let facts = SessionBadgeFacts(session)
        #expect(facts.badge(at: now) == .limited)
        #expect(facts.badge(at: now.addingTimeInterval(120)) == .none)
        session.agents[0].unread = true
        #expect(SessionBadgeFacts(session).badge(at: now.addingTimeInterval(120)) == .unread)
    }
}
