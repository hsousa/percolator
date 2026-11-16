import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #646: a session change publishes at once and reaches disk once per `saveDelay` per project, written off the actor.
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
        var sessionsFile: URL { projectDirectory.appending(path: "sessions.json") }

        /// What a daemon starting now (after a crash: no flush) loads.
        func reloaded() async throws -> StateStore {
            let store = StateStore(paths: paths, hub: EventHub())
            try await store.load()
            return store
        }

        /// Runs out the pending deferred save and waits until its write is done (or failed or skipped).
        func runSave(expectingChecks checks: Int = 1, after delay: Duration = StateStoreWriteBehindTests.delay) async {
            await clock.waitForSleepers(1)
            clock.advance(by: delay)
            _ = await waitFor { await store.deferredSaveChecks >= checks }
            await store.settleWrites()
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

    @Test func anUpdatePublishesAtOnceAndReachesDiskAfterTheSaveDelay() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        let before = try Data(contentsOf: f.sessionsFile)
        var events = f.hub.subscribe().makeAsyncIterator()

        try await f.store.updateSession(id) { $0.name = "renamed" }

        #expect(await events.next()?.event.sessionUpsertedName == "renamed", "published before any write")
        #expect(try Data(contentsOf: f.sessionsFile) == before, "no write on the actor turn")
        await f.runSave()
        _ = await waitFor { await f.store.deferredSaves == 1 }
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
        #expect(f.clock.sleeperCount == 1, "one deferred write per project, however many changes")
        await f.runSave()
        _ = await waitFor { await f.store.deferredSaves == 1 }
        #expect(await f.store.deferredSaves == 1)
        let reloaded = try await f.reloaded()
        #expect(await reloaded.session(Self.session("a").id)?.name == "three")
        #expect(await reloaded.session(Self.session("b").id)?.effectiveLayout.isCollapsed(.bottom) == true)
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

    @Test func anAgentTurnsStatusFlipIsWriteBehind() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        let before = try Data(contentsOf: f.sessionsFile)
        try await f.store.updateSession(id) { $0.status = .running }
        try await f.store.updateSession(id) { $0.status = .idle }
        try await f.store.updateSession(id) { $0.status = .waiting }

        #expect(try Data(contentsOf: f.sessionsFile) == before)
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

        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: f.projectDirectory.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.projectDirectory.path) }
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
        _ = await waitFor { await f.store.deferredSaves == 1 }
        #expect(await waitFor { f.clock.sleeperCount == 0 }, "flush took it and cancelled the timer")
        #expect(await f.store.deferredSaves == 1)
    }

    @Test func aPendingWriteNeverRecreatesARemovedProject() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        try await f.store.updateSession(Self.session().id) { $0.name = "renamed" }
        try await f.store.removeProject(Self.project.id)

        #expect(await waitFor { f.clock.sleeperCount == 0 }, "the removal cancelled the timer")
        await f.store.flush()
        await f.store.settleWrites()
        #expect(!FileManager.default.fileExists(atPath: f.projectDirectory.path))
    }

    @Test func aRemovalThatFailsLeavesTheProjectWritable() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        try await f.store.updateSession(id) { $0.name = "pending" }
        // A file where `removed-projects/` goes: the move into it fails, the project stays loaded.
        try Data().write(to: f.paths.root.appending(path: "removed-projects"))
        await #expect(throws: (any Error).self) { try await f.store.removeProject(Self.project.id) }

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
        #expect(f.clock.sleeperCount == 1, "one timer per pending project")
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
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: f.projectDirectory.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.projectDirectory.path) }

        await f.store.close()
        _ = await waitFor { await f.store.deferredSaveFailures == 1 }
        #expect(await f.store.deferredSaveFailures == 1)
        #expect(await f.store.pendingSaves == 0)
    }

    @Test func repeatedFailuresBackOff() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        let manager = FileManager.default
        try await f.store.updateSession(id) { $0.name = "x" }
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: f.projectDirectory.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.projectDirectory.path) }

        await f.runSave()
        _ = await waitFor { await f.store.deferredSaveFailures == 1 }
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
        try await f.store.removeSession(Self.session("b").id)

        #expect(await waitFor { f.clock.sleeperCount == 0 }, "the immediate write took the rename")
        let reloaded = try await f.reloaded()
        #expect(await reloaded.session(Self.session("b").id) == nil)
        #expect(await reloaded.session(Self.session("a").id)?.name == "renamed")
    }

    @Test func aFailedWriteIsRetriedAfterTwiceTheDelay() async throws {
        let f = try await makeFixture()
        defer { f.temp.remove() }
        let id = Self.session().id
        let manager = FileManager.default
        try await f.store.updateSession(id) { $0.name = "retried" }
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: f.projectDirectory.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.projectDirectory.path) }

        await f.runSave()
        _ = await waitFor { await f.store.deferredSaveFailures == 1 }
        #expect(await f.store.deferredSaveFailures == 1)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.projectDirectory.path)
        await f.runSave(expectingChecks: 2, after: Self.delay * 2)
        _ = await waitFor { await f.store.deferredSaves == 1 }

        #expect(await f.store.deferredSaves == 1)
        #expect(try await f.reloaded().session(id)?.name == "retried")
    }
}

/// The writer's ordering (#646): a write is dropped once a newer one for its project went out, or the project is gone.
@Suite(.timeLimit(.minutes(1))) struct SessionsFileWriterTests {
    static let project = ProjectID(host: HostID(rawValue: "test"), local: "p")

    final class Outcomes: Sendable {
        let values = Mutex<[SessionsFileWriter.Outcome]>([])
        var all: [SessionsFileWriter.Outcome] { values.withLock { $0 } }
        func record(_ outcome: SessionsFileWriter.Outcome) { values.withLock { $0.append(outcome) } }
    }

    func contents(_ url: URL) throws -> [String] {
        try JSONDecoder().decode([String].self, from: Data(contentsOf: url))
    }

    @Test func aDeferredWriteLandsOffTheCaller() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "p/sessions.json")
        let writer = SessionsFileWriter()
        let outcomes = Outcomes()

        writer.writeLater(["a"], to: url, of: Self.project, seq: 1, then: outcomes.record)
        await writer.drain()

        #expect(outcomes.all == [.written])
        #expect(try contents(url) == ["a"])
    }

    @Test func aDeferredWriteOlderThanAnImmediateOneIsSkipped() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "p/sessions.json")
        let writer = SessionsFileWriter()
        let outcomes = Outcomes()

        try writer.writeNow(["new"], to: url, of: Self.project, seq: 2)
        writer.writeLater(["old"], to: url, of: Self.project, seq: 1, then: outcomes.record)
        await writer.drain()

        #expect(outcomes.all == [.skipped])
        #expect(try contents(url) == ["new"])
    }

    @Test func nothingIsWrittenForAForgottenProject() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "p/sessions.json")
        let writer = SessionsFileWriter()
        let outcomes = Outcomes()

        writer.forget(Self.project)
        writer.writeLater(["a"], to: url, of: Self.project, seq: 1, then: outcomes.record)
        await writer.drain()

        #expect(outcomes.all == [.skipped])
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    @Test func aWriteThatCantLandReportsFailed() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let blocker = temp.url.appending(path: "p")
        try Data().write(to: blocker)
        let writer = SessionsFileWriter()
        let outcomes = Outcomes()

        writer.writeLater(["a"], to: blocker.appending(path: "sessions.json"), of: Self.project, seq: 1, then: outcomes.record)
        await writer.drain()

        #expect(outcomes.all == [.failed])
        #expect(throws: (any Error).self) {
            try writer.writeNow(["a"], to: blocker.appending(path: "sessions.json"), of: Self.project, seq: 2)
        }
    }
}

private extension Event {
    var sessionUpsertedName: String? {
        if case .sessionUpserted(let session) = self { session.name } else { nil }
    }
}
