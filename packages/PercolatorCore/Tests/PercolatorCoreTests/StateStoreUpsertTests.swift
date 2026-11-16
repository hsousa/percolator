import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #630: context usage leaves `session.upserted` for `agent.context`, and quiet upserts coalesce per session.
@Suite(.timeLimit(.minutes(1))) struct StateStoreUpsertTests {
    static let host = HostID(rawValue: "test")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "p", path: "/x/p", isGitRepository: false)
    static let agentID = AgentID(host: host, local: "a")
    static let window = StateStore.defaultUpsertWindow

    struct Fixture {
        let temp: TempDir
        let paths: PercolatorPaths
        let hub: EventHub
        let clock: ManualClock
        let store: StateStore
        let events: AsyncStream<SequencedEvent>

        var sessionsFile: URL { paths.projectDirectory(StateStoreUpsertTests.project.id).appending(path: "sessions.json") }

        /// The next event, skipping none.
        func next(_ iterator: inout AsyncStream<SequencedEvent>.Iterator) async -> Event? {
            await iterator.next()?.event
        }

        /// Runs out the `count` open windows and waits until the store has handled their ends. A pending deferred save
        /// (#646) sleeps on the same clock, much longer: counted, never run out.
        func endWindows(_ count: Int = 1) async {
            let before = await store.upsertWindowEnds
            await clock.waitForSleepers(count + (await store.pendingSaves))
            clock.advance(by: StateStoreUpsertTests.window)
            _ = await waitFor { await store.upsertWindowEnds >= before + count }
        }
    }

    static func session(_ local: String = "s", status: SessionStatus = .idle) -> Session {
        let date = Date(timeIntervalSince1970: 1)
        return Session(
            id: SessionID(host: host, local: local), projectID: project.id, name: local, workspace: .root, status: status,
            agents: [Agent(id: agentID, conversationID: nil, previousConversationIDs: [])], createdAt: date, lastActivityAt: date
        )
    }

    /// A store holding `project` and `sessions`, with every event so far read and every window closed.
    func makeFixture(_ sessions: [Session] = [Self.session()]) async throws -> (Fixture, AsyncStream<SequencedEvent>.Iterator) {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let hub = EventHub()
        let clock = ManualClock()
        let store = StateStore(paths: paths, hub: hub, clock: clock)
        let events = hub.subscribe()
        try await store.addProject(at: Self.project.path) { Self.project }
        for session in sessions { try await store.insert(session) }
        let fixture = Fixture(temp: temp, paths: paths, hub: hub, clock: clock, store: store, events: events)
        await fixture.endWindows(sessions.count)
        var iterator = events.makeAsyncIterator()
        while let event = await iterator.next(), event.seq != hub.lastSeq {}
        return (fixture, iterator)
    }

    // MARK: - Context usage (agent.context)

    @Test func aContextChangePublishesAgentContextWithoutAnUpsertOrAWrite() async throws {
        let (f, iterator) = try await makeFixture()
        var events = iterator
        defer { f.temp.remove() }
        let id = Self.session().id
        let before = try Data(contentsOf: f.sessionsFile)
        let usage = ContextUsage(usedTokens: 1200, windowTokens: 200_000)

        let stored = try await f.store.updateAgentContext(id, agent: Self.agentID) { _ in usage }

        #expect(stored.agents.first?.context == usage)
        #expect(await f.next(&events) == .agentContext(AgentContext(sessionID: id, agentID: Self.agentID, context: usage)))
        #expect(try Data(contentsOf: f.sessionsFile) == before, "a context tick writes no file")
        #expect(await f.store.session(id)?.agents.first?.context == usage)
        #expect(await f.store.welcomeState().snapshot.sessions.first?.agents.first?.context == usage)
    }

    @Test func theContextReachesDiskWithTheSessionsNextSave() async throws {
        let (f, _) = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        let usage = ContextUsage(usedTokens: 7)
        try await f.store.updateAgentContext(id, agent: Self.agentID) { _ in usage }
        try await f.store.updateSession(id) { $0.status = .archived }

        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.session(id)?.agents.first?.context == usage)
    }

    @Test func anUnsavedContextIsWrittenOnceAfterTheSaveDelay() async throws {
        let (f, _) = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        try await f.store.updateAgentContext(id, agent: Self.agentID) { _ in ContextUsage(usedTokens: 1) }
        let latest = ContextUsage(usedTokens: 2, windowTokens: 100)
        try await f.store.updateAgentContext(id, agent: Self.agentID) { _ in latest }
        #expect(await f.store.deferredSaves == 0)

        await f.clock.waitForSleepers(1)
        #expect(f.clock.sleeperCount == 1, "one deferred write per project, however many ticks")
        f.clock.advance(by: StateStore.defaultSaveDelay)
        _ = await waitFor { await f.store.deferredSaves == 1 }

        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.session(id)?.agents.first?.context == latest, "a restart keeps the gauge")
    }

    @Test func aSaveInTheMeantimeTakesTheContextAndTheDeferredWriteSkips() async throws {
        let (f, _) = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        try await f.store.updateAgentContext(id, agent: Self.agentID) { _ in ContextUsage(usedTokens: 1) }
        try await f.store.updateSession(id) { $0.status = .archived }
        let saved = try Data(contentsOf: f.sessionsFile)

        #expect(await f.store.pendingSaves == 0, "nothing left to write: the deferred write is cancelled")
        await f.store.flush()
        #expect(try Data(contentsOf: f.sessionsFile) == saved)
    }

    @Test func anUnchangedContextPublishesNothing() async throws {
        let (f, _) = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        let usage = ContextUsage(usedTokens: 7)
        try await f.store.updateAgentContext(id, agent: Self.agentID) { _ in usage }
        let seq = f.hub.lastSeq
        try await f.store.updateAgentContext(id, agent: Self.agentID) { _ in usage }
        try await f.store.updateAgentContext(id, agent: Self.agentID) { _ in nil }
        #expect(f.hub.lastSeq == seq, "the same value, or none, changes nothing")
    }

    @Test func anArchivedSessionOrAnUnknownAgentKeepsItsContext() async throws {
        let archived = Self.session("old", status: .archived)
        let (f, _) = try await makeFixture([Self.session(), archived])
        defer { f.temp.remove() }
        let seq = f.hub.lastSeq
        try await f.store.updateAgentContext(archived.id, agent: Self.agentID) { _ in ContextUsage(usedTokens: 1) }
        try await f.store.updateAgentContext(Self.session().id, agent: AgentID(host: Self.host, local: "other")) { _ in
            ContextUsage(usedTokens: 1)
        }
        #expect(f.hub.lastSeq == seq)
        #expect(await f.store.session(archived.id)?.agents.first?.context == nil)
        await #expect(throws: StateError.unknownSession(SessionID(host: Self.host, local: "gone"))) {
            try await f.store.updateAgentContext(SessionID(host: Self.host, local: "gone"), agent: Self.agentID) { _ in nil }
        }
    }

    // MARK: - Coalescing

    @Test func aBurstOfQuietChangesPublishesTheFirstAtOnceAndOnlyTheLatestAfterTheWindow() async throws {
        let (f, iterator) = try await makeFixture()
        var events = iterator
        defer { f.temp.remove() }
        let id = Self.session().id

        let first = try await f.store.updateSession(id) { $0.lastActivityAt = Date(timeIntervalSince1970: 10) }
        #expect(await f.next(&events) == .sessionUpserted(first), "the first change of a quiet session goes at once")
        let seq = f.hub.lastSeq
        try await f.store.updateSession(id) { $0.lastActivityAt = Date(timeIntervalSince1970: 11) }
        let latest = try await f.store.updateSession(id) { $0.lastActivityAt = Date(timeIntervalSince1970: 12) }
        #expect(f.hub.lastSeq == seq, "changes inside the window are held")
        #expect(await f.store.session(id) == latest, "the store has them at once")

        await f.endWindows()
        #expect(await f.next(&events) == .sessionUpserted(latest), "the window's end publishes the latest only")
        #expect(f.hub.lastSeq == seq + 1)

        // A window that ends with nothing held closes: the next change goes at once again.
        await f.endWindows()
        #expect(f.clock.sleeperCount == 1, "only the pending deferred save")
        let again = try await f.store.updateSession(id) { $0.lastActivityAt = Date(timeIntervalSince1970: 13) }
        #expect(await f.next(&events) == .sessionUpserted(again))
    }

    @Test func anEdgeChangeIsNeverHeldAndSupersedesTheHeldOne() async throws {
        let (f, iterator) = try await makeFixture()
        var events = iterator
        defer { f.temp.remove() }
        let id = Self.session().id
        _ = try await f.store.updateSession(id) { $0.lastActivityAt = Date(timeIntervalSince1970: 10) }
        _ = await f.next(&events)
        try await f.store.updateSession(id) { $0.lastActivityAt = Date(timeIntervalSince1970: 11) }

        // Status, unread, agents, layout, name: what notifications and a person's clicks wait on.
        let edges: [@Sendable (inout Session) -> Void] = [
            { $0.status = .running }, { $0.unread = true }, { $0.agents[0].runningTasks = 2 }, { $0.name = "renamed" },
        ]
        for edge in edges {
            let changed = try await f.store.updateSession(id, edge)
            #expect(await f.next(&events) == .sessionUpserted(changed), "an edge goes at once")
        }
        let seq = f.hub.lastSeq
        await f.endWindows()
        #expect(f.hub.lastSeq == seq, "the held change went out with the edge: nothing left to publish")
    }

    @Test func anotherEventPublishesTheHeldUpsertsFirst() async throws {
        let (f, iterator) = try await makeFixture()
        var events = iterator
        defer { f.temp.remove() }
        let id = Self.session().id
        _ = try await f.store.updateSession(id) { $0.lastActivityAt = Date(timeIntervalSince1970: 10) }
        _ = await f.next(&events)
        let held = try await f.store.updateSession(id) { $0.lastActivityAt = Date(timeIntervalSince1970: 11) }

        try await f.store.updateAgentContext(id, agent: Self.agentID) { _ in ContextUsage(usedTokens: 3) }

        #expect(await f.next(&events) == .sessionUpserted(held), "the held upsert keeps its place ahead of later events")
        guard case .agentContext = await f.next(&events) else { Issue.record("expected agent.context"); return }
        let seq = f.hub.lastSeq
        await f.endWindows()
        #expect(f.hub.lastSeq == seq, "nothing is published twice")
    }

    @Test func anEventAboutAnotherSessionOrTheHostLeavesAHeldUpsertHeld() async throws {
        let other = Self.session("t")
        let (f, iterator) = try await makeFixture([Self.session(), other])
        var events = iterator
        defer { f.temp.remove() }
        let id = Self.session().id
        _ = try await f.store.updateSession(id) { $0.lastActivityAt = Date(timeIntervalSince1970: 10) }
        _ = await f.next(&events)
        let held = try await f.store.updateSession(id) { $0.lastActivityAt = Date(timeIntervalSince1970: 11) }

        // Another agent's reply ticks, host usage: neither depends on this session's held state.
        try await f.store.updateAgentContext(other.id, agent: Self.agentID) { _ in ContextUsage(usedTokens: 3) }
        await f.store.setUsage(account: "acct", AccountUsage(fiveHour: nil, sevenDay: nil, updatedAt: Date(timeIntervalSince1970: 1)))
        guard case .agentContext = await f.next(&events) else { Issue.record("expected agent.context"); return }
        #expect(await f.next(&events)?.name == "usage")

        await f.endWindows()
        #expect(await f.next(&events) == .sessionUpserted(held), "it waits for its own window")
    }

    @Test func removingASessionPublishesItsHeldUpsertBeforeTheRemovalAndNothingAfter() async throws {
        let (f, iterator) = try await makeFixture()
        var events = iterator
        defer { f.temp.remove() }
        let id = Self.session().id
        _ = try await f.store.updateSession(id) { $0.lastActivityAt = Date(timeIntervalSince1970: 10) }
        _ = await f.next(&events)
        let held = try await f.store.updateSession(id) { $0.lastActivityAt = Date(timeIntervalSince1970: 11) }

        try await f.store.removeSession(id)

        #expect(await f.next(&events) == .sessionUpserted(held))
        #expect(await f.next(&events) == .sessionRemoved(SessionRemoved(sessionID: id, projectID: Self.project.id)))
        let seq = f.hub.lastSeq
        await f.endWindows()
        #expect(f.hub.lastSeq == seq, "a removed session is never published again")
    }

    @Test func aZeroWindowPublishesEveryUpsertAtOnce() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let hub = EventHub()
        let clock = ManualClock()
        let store = StateStore(paths: paths, hub: hub, clock: clock, upsertWindow: .zero)
        try await store.addProject(at: Self.project.path) { Self.project }
        try await store.insert(Self.session())
        let seq = hub.lastSeq
        try await store.updateSession(Self.session().id) { $0.lastActivityAt = Date(timeIntervalSince1970: 10) }
        try await store.updateSession(Self.session().id) { $0.lastActivityAt = Date(timeIntervalSince1970: 11) }
        #expect(hub.lastSeq == seq + 2)
        // The one sleeper is the deferred save's timer (#646, #760); an upsert window would be a second.
        await clock.waitForSleepers(1)
        #expect(clock.sleeperCount == 1, "no window is ever opened")
        clock.advance(by: StateStore.defaultSaveDelay)
    }

    @Test func eachSessionHasItsOwnWindow() async throws {
        let other = Self.session("t")
        let (f, iterator) = try await makeFixture([Self.session(), other])
        var events = iterator
        defer { f.temp.remove() }
        let a = try await f.store.updateSession(Self.session().id) { $0.lastActivityAt = Date(timeIntervalSince1970: 10) }
        let b = try await f.store.updateSession(other.id) { $0.lastActivityAt = Date(timeIntervalSince1970: 10) }
        #expect(await f.next(&events) == .sessionUpserted(a))
        #expect(await f.next(&events) == .sessionUpserted(b), "a quiet change of another session isn't held by this one's window")
    }
}
