import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #646, #1001: a session change publishes at once and reaches the database once per `saveDelay`: every dirty session's
/// row in one transaction, on the store's actor.
@Suite(.timeLimit(.minutes(1))) struct StateStoreWriteBehindTests {
    static let host = HostID(rawValue: "test")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "p", path: "/x/p", isGitRepository: false)
    static let delay = StateStore.defaultSaveDelay

    struct Fixture {
        let temp: TempDir
        let paths: PercolatorPaths
        let hub: EventHub
        let clock: ManualClock
        let store: StateStore

        var projectDirectory: URL { paths.projectDirectory(StateStoreWriteBehindTests.project.id) }

        /// What a daemon starting now (after a crash: no flush) loads.
        func reloaded() async throws -> StateStore {
            let store = StateStore(paths: paths, hub: EventHub())
            try await store.load()
            return store
        }

        /// The session's stored payload text.
        func stored(_ id: SessionID) throws -> String? {
            try StateRows.sessionJSON(paths, id)
        }

        /// Runs out the pending deferred save and waits until it committed (or failed).
        func runSave(expectingChecks checks: Int = 1, after delay: Duration = StateStoreWriteBehindTests.delay) async {
            await clock.waitForSleepers(1)
            clock.advance(by: delay)
            _ = await waitFor { await store.deferredSaveChecks >= checks }
        }
    }

    static func session(_ local: String = "s", status: SessionStatus = .idle) -> Session {
        let date = Date(timeIntervalSince1970: 1)
        return Session(
            id: SessionID(host: host, local: local), projectID: project.id, name: local, workspace: .root, status: status,
            agents: [], createdAt: date, lastActivityAt: date
        )
    }

    func makeFixture(_ sessions: [Session] = [Self.session()]) async throws -> Fixture {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let hub = EventHub()
        let clock = ManualClock()
        let store = StateStore(paths: paths, hub: hub, clock: clock, upsertWindow: .zero)
        try await store.addProject(at: Self.project.path) { Self.project }
        for session in sessions { try await store.insert(session) }
        return Fixture(temp: temp, paths: paths, hub: hub, clock: clock, store: store)
    }

    @Test func anUpdatePublishesAtOnceAndReachesTheDatabaseAfterTheSaveDelay() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        let before = try f.stored(id)
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.store.updateSession(id) { $0.name = "renamed" }

        #expect(await events.next()?.event.sessionUpsertedName == "renamed", "published before any write")
        #expect(try f.stored(id) == before, "no write on the actor turn")
        await f.runSave()
        #expect(await f.store.deferredSaves == 1)
        #expect(try await f.reloaded().session(id)?.name == "renamed")
    }

    @Test func updatesWithinOneWindowWriteOnce() async throws {
        let f = try await makeFixture([Self.session("a"), Self.session("b")])
        defer { f.temp.remove() }
        for name in ["one", "two", "three"] {
            try await f.store.updateSession(Self.session("a").id) { $0.name = name }
        }
        try await f.store.applyLayout(.setCollapsed(.bottom, true), to: Self.session("b").id)

        await f.clock.waitForSleepers(1)
        #expect(f.clock.sleeperCount == 1, "one deferred write, however many changes and sessions")
        await f.runSave()
        #expect(await f.store.deferredSaves == 1)
        let reloaded = try await f.reloaded()
        #expect(await reloaded.session(Self.session("a").id)?.name == "three")
        #expect(await reloaded.session(Self.session("b").id)?.effectiveLayout.isCollapsed(.bottom) == true)
    }

    /// Projects share the one deferred transaction (#1001: rows, not a file per project).
    @Test func dirtySessionsOfSeveralProjectsWriteInOneDeferredSave() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let second = Project(id: ProjectID(host: Self.host, local: "q"), name: "q", path: "/x/q", isGitRepository: false)
        try await f.store.addProject(at: second.path) { second }
        var other = Self.session("t")
        other.projectID = second.id
        try await f.store.insert(other)
        try await f.store.updateSession(Self.session().id) { $0.name = "first" }
        try await f.store.updateSession(other.id) { $0.name = "second" }

        await f.clock.waitForSleepers(1)
        #expect(f.clock.sleeperCount == 1)
        await f.runSave()
        #expect(await f.store.deferredSaves == 1)
        let reloaded = try await f.reloaded()
        #expect(await reloaded.session(Self.session().id)?.name == "first")
        #expect(await reloaded.session(other.id)?.name == "second")
    }

    /// A deferred save is one transaction: a failing row takes the others' changes with it, all retried together.
    @Test func aDeferredSaveCommitsAllDirtySessionsOrNone() async throws {
        let f = try await makeFixture([Self.session("a"), Self.session("b")])
        defer { f.temp.remove() }
        let (a, b) = (Self.session("a").id, Self.session("b").id)
        try await f.store.updateSession(a) { $0.name = "a2" }
        try await f.store.updateSession(b) { $0.name = "b2" }
        try StateRows.failWrites(f.paths, ofSession: b)

        await f.runSave()
        #expect(await f.store.deferredSaveFailures == 1)
        let crashed = try await f.reloaded()
        #expect(await crashed.session(a)?.name == "a", "a's change rolled back with b's")
        #expect(await crashed.session(b)?.name == "b")

        try StateRows.allowWrites(f.paths, of: "session")
        await f.runSave(expectingChecks: 2, after: Self.delay * 2)
        #expect(await f.store.deferredSaves == 1)
        let reloaded = try await f.reloaded()
        #expect(await reloaded.session(a)?.name == "a2")
        #expect(await reloaded.session(b)?.name == "b2")
    }

    @Test func aCrashLosesOnlyTheOpenWindow() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        try await f.store.updateSession(id) { $0.name = "saved" }
        await f.runSave()
        try await f.store.updateSession(id) { $0.name = "unsaved" }

        #expect(try await f.reloaded().session(id)?.name == "saved")
    }

    @Test func aStatusChangeWritesAtOnceWithTheChangesBeforeIt() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        try await f.store.updateSession(id) { $0.name = "renamed" }
        try await f.store.updateSession(id) { $0.status = .archived }

        let reloaded = try await f.reloaded()
        #expect(await reloaded.session(id)?.status == .archived)
        #expect(await reloaded.session(id)?.name == "renamed")
        #expect(await waitFor { f.clock.sleeperCount == 0 }, "the immediate write took it and cancelled the timer")
        #expect(await f.store.pendingSaves == 0)
    }

    /// An immediate write of one session leaves another's deferred change pending.
    @Test func anImmediateWriteKeepsOtherSessionsPending() async throws {
        let f = try await makeFixture([Self.session("a"), Self.session("b")])
        defer { f.temp.remove() }
        try await f.store.updateSession(Self.session("a").id) { $0.name = "pending" }
        try await f.store.updateSession(Self.session("b").id) { $0.status = .archived }

        #expect(await f.store.pendingSaves == 1)
        #expect(try await f.reloaded().session(Self.session("a").id)?.name == "a")
        await f.runSave()
        #expect(try await f.reloaded().session(Self.session("a").id)?.name == "pending")
    }

    @Test func anAgentTurnsStatusFlipIsWriteBehind() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        let before = try f.stored(id)
        try await f.store.updateSession(id) { $0.status = .running }
        try await f.store.updateSession(id) { $0.status = .idle }
        try await f.store.updateSession(id) { $0.status = .waiting }

        #expect(try f.stored(id) == before)
        await f.runSave()
        #expect(try await f.reloaded().session(id)?.status == .waiting)
    }

    @Test func leavingCreatingWritesAtOnce() async throws {
        let f = try await makeFixture([Self.session(status: .creating)])
        defer { f.temp.remove() }
        let id = Self.session().id
        try await f.store.updateSession(id) { $0.status = .idle }

        #expect(try await f.reloaded().session(id)?.status == .idle, "a crash now must not let reconcile drop it")
    }

    @Test func aDurableUpdateWritesAtOnceAndThrowsAFailedWriteLeavingMemoryAlone() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        try await f.store.updateSession(id, durable: true) { $0.name = "durable" }
        #expect(try await f.reloaded().session(id)?.name == "durable")

        try StateRows.failWrites(f.paths, of: "session")
        await #expect(throws: (any Error).self) { try await f.store.updateSession(id, durable: true) { $0.name = "refused" } }
        #expect(await f.store.session(id)?.name == "durable")
    }

    @Test func flushWritesEveryPendingChangeAtOnce() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        try await f.store.updateSession(id) { $0.name = "flushed" }

        await f.store.flush()

        #expect(try await f.reloaded().session(id)?.name == "flushed")
        #expect(await waitFor { f.clock.sleeperCount == 0 }, "flush took it and cancelled the timer")
        #expect(await f.store.deferredSaves == 1)
        #expect(await f.store.pendingSaves == 0)
    }

    /// The removal commits its rows' deletion (sessions cascade) and drops their pending changes: no later write brings
    /// them or the folder back.
    @Test func aPendingWriteNeverRecreatesARemovedProject() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        try FileManager.default.createDirectory(at: f.projectDirectory, withIntermediateDirectories: true)
        try await f.store.updateSession(Self.session().id) { $0.name = "renamed" }
        try await f.store.removeProject(Self.project.id)

        #expect(await waitFor { f.clock.sleeperCount == 0 }, "the removal cancelled the timer")
        await f.store.flush()
        #expect(await f.store.pendingSaves == 0)
        #expect(try StateRows.read(f.paths).projects.isEmpty)
        #expect(try StateRows.read(f.paths).sessions.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.projectDirectory.path))
    }

    @Test func aRemovalThatFailsLeavesTheProjectWritable() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        try FileManager.default.createDirectory(at: f.projectDirectory, withIntermediateDirectories: true)
        try await f.store.updateSession(id) { $0.name = "pending" }
        try StateRows.failWrites(f.paths, of: "project")
        await #expect(throws: (any Error).self) { try await f.store.removeProject(Self.project.id) }
        #expect(FileManager.default.fileExists(atPath: f.projectDirectory.path), "the folder goes only after the commit")
        try StateRows.allowWrites(f.paths, of: "project")

        try await f.store.updateSession(id) { $0.status = .archived }
        let reloaded = try await f.reloaded()
        #expect(await reloaded.session(id)?.status == .archived, "later writes still land")
        #expect(await reloaded.session(id)?.name == "pending", "the pending change survived the failed removal")
    }

    @Test func aClearedPendingWriteCancelsItsTimer() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        try await f.store.updateSession(id) { $0.name = "a" }
        await f.clock.waitForSleepers(1)
        try await f.store.updateSession(id) { $0.status = .archived }

        #expect(await waitFor { f.clock.sleeperCount == 0 }, "the immediate write took it: no stale timer left")
        try await f.store.updateSession(id) { $0.name = "b" }
        await f.clock.waitForSleepers(1)
        #expect(f.clock.sleeperCount == 1, "one timer while anything is pending")
    }

    @Test func closeWritesThenRefusesNewDeferredWrites() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        try await f.store.updateSession(id) { $0.name = "closed" }

        await f.store.close()
        #expect(try await f.reloaded().session(id)?.name == "closed")
        try await f.store.updateSession(id) { $0.name = "after" }
        #expect(await f.store.pendingSaves == 0, "a closed store schedules nothing (another daemon may own the home)")
        #expect(try await f.reloaded().session(id)?.name == "closed")
    }

    @Test func aClosedStoreNeverRetriesAFailedWrite() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        try await f.store.updateSession(id) { $0.name = "refused" }
        try StateRows.failWrites(f.paths, of: "session")

        await f.store.close()
        #expect(await f.store.deferredSaveFailures == 1)
        #expect(await f.store.pendingSaves == 0)
    }

    @Test func repeatedFailuresBackOff() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        try await f.store.updateSession(id) { $0.name = "x" }
        try StateRows.failWrites(f.paths, of: "session")

        await f.runSave()
        #expect(await f.store.deferredSaveFailures == 1)
        await f.clock.waitForSleepers(1)
        f.clock.advance(by: Self.delay)
        #expect(f.clock.sleeperCount == 1, "the retry after one failure waits twice the delay")
        f.clock.advance(by: Self.delay)
        _ = await waitFor { await f.store.deferredSaveChecks == 2 }
        #expect(await f.store.deferredSaveChecks == 2)
    }

    @Test func aRemovedSessionStaysRemovedAfterAPendingWrite() async throws {
        let f = try await makeFixture([Self.session("a"), Self.session("b")])
        defer { f.temp.remove() }
        try await f.store.updateSession(Self.session("a").id) { $0.name = "renamed" }
        try await f.store.updateSession(Self.session("b").id) { $0.name = "doomed" }
        try await f.store.removeSession(Self.session("b").id)

        await f.runSave()
        let reloaded = try await f.reloaded()
        #expect(await reloaded.session(Self.session("b").id) == nil)
        #expect(await reloaded.session(Self.session("a").id)?.name == "renamed")
    }

    @Test func aFailedWriteIsRetriedAfterTwiceTheDelay() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        try await f.store.updateSession(id) { $0.name = "retried" }
        try StateRows.failWrites(f.paths, of: "session")

        await f.runSave()
        #expect(await f.store.deferredSaveFailures == 1)
        try StateRows.allowWrites(f.paths, of: "session")
        await f.runSave(expectingChecks: 2, after: Self.delay * 2)

        #expect(await f.store.deferredSaves == 1)
        #expect(try await f.reloaded().session(id)?.name == "retried")
    }

    /// A timer that woke after an immediate write cancelled it and a new change scheduled another does nothing: the new
    /// timer stays tracked and writes on its own schedule.
    @Test func aStaleTimerNeverTakesTheNewOnesPlace() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        try await f.store.updateSession(id) { $0.name = "first" }
        let stale = await f.store.saveTimerToken
        try await f.store.updateSession(id) { $0.status = .archived }
        try await f.store.updateSession(id) { $0.name = "second" }
        #expect(await f.store.saveTimerToken != stale)

        await f.store.runDeferredSave(stale)
        #expect(await f.store.pendingSaves == 1, "the new timer is still the store's")
        #expect(await f.store.deferredSaves == 0)
        #expect(try await f.reloaded().session(id)?.name == "first")
        await f.runSave(expectingChecks: 2)
        #expect(await f.store.deferredSaves == 1)
        #expect(try await f.reloaded().session(id)?.name == "second")
    }

    /// Memory only (ADR 0026: no usable database): changes stay in memory, nothing is scheduled.
    @Test func aMemoryOnlyStoreSchedulesNothing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let clock = ManualClock()
        let store = StateStore(paths: PercolatorPaths(root: temp.url), hub: EventHub(), database: nil, clock: clock, upsertWindow: .zero)
        try await store.addProject(at: Self.project.path) { Self.project }
        try await store.insert(Self.session())
        try await store.updateSession(Self.session().id) { $0.name = "memory" }
        #expect(await store.pendingSaves == 0)
        #expect(store.database == nil)
        #expect(await store.session(Self.session().id)?.name == "memory")
        await store.flush()
        #expect(!FileManager.default.fileExists(atPath: PercolatorPaths(root: temp.url).databaseFile.path))
    }
}

private extension Event {
    var sessionUpsertedName: String? {
        if case .sessionUpserted(let session) = self { session.name } else { nil }
    }
}
