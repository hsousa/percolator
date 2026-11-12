import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// `ProjectConfigWatcher` (#248): one stream per git project root, filtered to the two config files, 200 ms debounce;
/// a change refreshes the project's settings and reconciles its running agents.
@Suite(.timeLimit(.minutes(3))) struct ProjectConfigWatcherTests {
    static func project(at path: String = "/tmp/repo", git: Bool = true) -> Project {
        Project(id: ProjectID(host: HostID(rawValue: "test")), name: "repo", path: path, isGitRepository: git)
    }

    // MARK: Path filter

    @Test func onlyTheTwoConfigFilesAtTheRootCount() {
        let root = "/private/var/folders/x/repo"
        #expect(ProjectConfigWatcher.isConfigFile("/private/var/folders/x/repo/.percolator.json", root: root))
        #expect(ProjectConfigWatcher.isConfigFile("/private/var/folders/x/repo/.percolator.local.json", root: root))
        // FSEvents and the stored path can disagree on the `/var` → `/private/var` symlink.
        #expect(ProjectConfigWatcher.isConfigFile("/var/folders/x/repo/.percolator.local.json", root: root))
        #expect(!ProjectConfigWatcher.isConfigFile("/private/var/folders/x/repo/README.md", root: root))
        #expect(!ProjectConfigWatcher.isConfigFile("/private/var/folders/x/repo/sub/.percolator.json", root: root))
        #expect(!ProjectConfigWatcher.isConfigFile("/private/var/folders/x/repo/.percolator.json.sb-1234", root: root))
        #expect(!ProjectConfigWatcher.isConfigFile("/private/var/folders/x/repo/.git/.percolator.json", root: root))
        #expect(!ProjectConfigWatcher.isConfigFile("/private/var/folders/x/other/.percolator.json", root: root))
    }

    @Test func theClaudeFilesThatAreTrustItemsCountToo() {
        let root = "/private/var/folders/x/repo"
        #expect(ProjectConfigWatcher.isConfigFile("/private/var/folders/x/repo/.mcp.json", root: root))
        #expect(ProjectConfigWatcher.isConfigFile("/private/var/folders/x/repo/.claude/settings.json", root: root))
        #expect(ProjectConfigWatcher.isConfigFile("/var/folders/x/repo/.claude/settings.json", root: root))
        #expect(!ProjectConfigWatcher.isConfigFile("/private/var/folders/x/repo/settings.json", root: root))
        #expect(!ProjectConfigWatcher.isConfigFile("/private/var/folders/x/repo/sub/.claude/settings.json", root: root))
        #expect(!ProjectConfigWatcher.isConfigFile("/private/var/folders/x/repo/sub/.mcp.json", root: root))
    }

    @Test func theResolvedIconImageCountsToo() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let root = temp.url.canonicalized
        let id = Self.project().id
        let paths = IconWatchPaths()
        #expect(!paths.matches(id, eventPath: root.appending(path: "assets/logo.png").path))
        paths.set(id, path: "assets/logo.png", root: root)
        #expect(paths.matches(id, eventPath: root.appending(path: "assets/logo.png").path))
        // Reported through `/var` while the stored root is `/private/var` (or the file is gone): canonicalized.
        let viaVar = root.path.replacingOccurrences(of: "/private/var/", with: "/var/") + "/assets/logo.png"
        #expect(paths.matches(id, eventPath: viaVar))
        #expect(!paths.matches(id, eventPath: root.appending(path: "assets/other.png").path))
        #expect(!paths.matches(id, eventPath: root.appending(path: "logo.png").path))
        #expect(!paths.matches(ProjectID(host: HostID(rawValue: "other")), eventPath: root.appending(path: "assets/logo.png").path))
        paths.set(id, path: nil, root: root)
        #expect(!paths.matches(id, eventPath: root.appending(path: "assets/logo.png").path))
    }

    // MARK: Fake file system: deterministic

    @Test(.timeLimit(.minutes(1)))
    func aBurstOfEventsBecomesOneCallbackAfterTheDebounce() async throws {
        let fake = FakeWatching(), clock = ManualClock()
        let (calls, continuation) = AsyncStream.makeStream(of: ProjectID.self)
        let watcher = ProjectConfigWatcher(watching: fake, debounce: .milliseconds(200), clock: clock) { continuation.yield($0) }
        let project = Self.project()
        await watcher.watch(project)
        for _ in 0 ..< 5 { fake.fire() }
        await clock.waitForSleepers(1)
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .milliseconds(199))
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .milliseconds(1))
        var iterator = calls.makeAsyncIterator()
        #expect(await iterator.next() == project.id)
        #expect(clock.sleeperCount == 0)
        // A later event starts a new window.
        fake.fire()
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(200))
        #expect(await iterator.next() == project.id)
        await watcher.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func eachEventRestartsTheWindow() async throws {
        let fake = FakeWatching(), clock = ManualClock()
        let fired = Atomic<Int>(0)
        let (calls, continuation) = AsyncStream.makeStream(of: ProjectID.self)
        let watcher = ProjectConfigWatcher(watching: fake, debounce: .milliseconds(200), clock: clock) {
            fired.add(1, ordering: .relaxed)
            continuation.yield($0)
        }
        await watcher.watch(Self.project())
        fake.fire()
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(150))
        fake.fire()
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(199))
        #expect(fired.load(ordering: .relaxed) == 0)
        clock.advance(by: .milliseconds(1))
        var iterator = calls.makeAsyncIterator()
        _ = await iterator.next()
        #expect(fired.load(ordering: .relaxed) == 1)
        await watcher.stopAll()
    }

    @Test(.timeLimit(.minutes(1)))
    func unwatchStopsTheHandleAndDropsAPendingChange() async throws {
        let fake = FakeWatching(), clock = ManualClock()
        let watcher = ProjectConfigWatcher(watching: fake, debounce: .milliseconds(200), clock: clock) { _ in
            Issue.record("called after unwatch")
        }
        let project = Self.project()
        await watcher.watch(project)
        fake.fire()
        await clock.waitForSleepers(1)
        await watcher.unwatch(project.id)
        #expect(fake.stopped == 1)
        #expect(clock.sleeperCount == 0)
        #expect(await watcher.watchedProjects.isEmpty)
        clock.advance(by: .seconds(1))
        fake.fire()
        #expect(clock.sleeperCount == 0)
    }

    @Test func onlyGitProjectsAreWatchedOnceEach() async {
        let fake = FakeWatching()
        let watcher = ProjectConfigWatcher(watching: fake) { _ in }
        await watcher.watch(Self.project(git: false))
        #expect(fake.started == 0)
        let a = Self.project(at: "/tmp/a"), b = Self.project(at: "/tmp/b")
        await watcher.watch(a)
        await watcher.watch(a)
        await watcher.watch(b)
        #expect(fake.started == 2)
        #expect(await watcher.watchedProjects == [a.id, b.id])
        await watcher.stopAll()
        #expect(fake.stopped == 2)
        #expect(await watcher.watchedProjects.isEmpty)
    }

    @Test func aRefusedWatchIsNotKept() async {
        let watcher = ProjectConfigWatcher(watching: RefusingWatching()) { _ in }
        await watcher.watch(Self.project())
        #expect(await watcher.watchedProjects.isEmpty)
    }

    // MARK: Real FSEvents

    /// The real stream reaches the callback for both config files, never for another file, and stops on unwatch. How a
    /// burst coalesces is `aBurstOfEventsBecomesOneCallbackAfterTheDebounce`'s (fake stream, manual clock): here five
    /// saves under load can straddle the 200 ms window, or an earlier save's event can land after `settled`'s quiet
    /// second, so an exact count flaked (#496).
    @Test(.timeLimit(.minutes(3)))
    func realStreamReportsBothConfigFilesIgnoresOtherFilesAndStopsOnUnwatch() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let calls = CallCounter()
        let watcher = ProjectConfigWatcher(watching: FSEventsWatching(latency: 0.05)) { _ in calls.record() }
        let project = Self.project(at: repo.path)
        await watcher.watch(project)
        // The stream starts asynchronously: rewrite until it reports.
        #expect(try await calls.rewrite(repo.appending(path: ".percolator.local.json"), untilPast: 0))

        // Atomic saves (temp file + rename) of the local file report.
        let baseline = try await calls.settled()
        for index in 0 ..< 5 {
            try GitFixture.write("{\"n\": \(index)}\n", to: ".percolator.local.json", in: repo)
        }
        #expect(await calls.wait(past: baseline))

        // Another file under the root: nothing.
        #expect(try await calls.staysQuiet { try GitFixture.write("x\n", to: "README.md", in: repo) })

        // The shared file counts too.
        let before = try await calls.settled()
        try GitFixture.write("{}\n", to: ".percolator.json", in: repo)
        #expect(await calls.wait(past: before))

        await watcher.unwatch(project.id)
        #expect(try await calls.staysQuiet { try GitFixture.write("{\"n\": 9}\n", to: ".percolator.local.json", in: repo) })
    }

    // MARK: Through SessionManager

    /// Starts the manager's watcher, adds the fixture's repo and primes the stream by writing `tint` to the local file
    /// until the project's settings show it.
    static func watchedProject(_ f: ManagerFixture, tint: String = "#000001") async throws -> Project {
        await f.manager.startConfigWatcher(watching: FSEventsWatching(latency: 0.05))
        let project = try await f.manager.addProject(path: f.repo.path)
        // FSEvents can miss the first write while the stream starts, so the file is rewritten, but with a doubling gap:
        // each rewrite restarts the debounce window, and under full-suite load an event takes over a second to reach the
        // refresh (task scheduling plus a `git ls-files` per refresh), so a fixed cadence could keep it from ever firing.
        let write = { try GitFixture.write(#"{"appearance": {"tint": "\#(tint)"}}"#, to: ".percolator.local.json", in: f.repo) }
        let primed = try await rewriting(write) { await f.store.project(project.id)?.settings?[.tint].user == .string(tint) }
        #expect(primed)
        return try #require(await f.store.project(project.id))
    }

    @Test(.timeLimit(.minutes(3)))
    func anExternalEditPublishesExactlyOneUpsertWithTheNewSettings() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await Self.watchedProject(f)
        var events = f.hub.subscribe().makeAsyncIterator()
        try GitFixture.write(##"{"appearance": {"tint": "#000002"}}"##, to: ".percolator.local.json", in: f.repo)
        var upserts = 0
        while let event = await events.next() {
            guard case .projectUpserted(let upserted) = event.event, upserted.id == project.id else { continue }
            upserts += 1
            if upserted.settings?[.tint].user == .string("#000002") { break }
        }
        #expect(upserts == 1)
        // Late duplicate events (the rename's) refresh again but change nothing: no second upsert.
        try await Task.sleep(for: .milliseconds(800))
        try await f.store.updateProject(project.id) { $0.name = "marker" }
        while let event = await events.next() {
            guard case .projectUpserted(let upserted) = event.event, upserted.id == project.id else { continue }
            if upserted.name == "marker" { break }
            upserts += 1
        }
        #expect(upserts == 1)
        await f.manager.stopConfigWatcher()
    }

    /// Editing the resolved icon image (no config file touched) refreshes the project: a new token, live (#133).
    @Test(.timeLimit(.minutes(3)))
    func editingTheResolvedIconImageRefreshesTheToken() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await Self.watchedProject(f)
        let logo = f.repo.appending(path: "logo.png")
        try Data(repeating: 0x41, count: 9).write(to: logo)
        _ = try await f.update(project, .icon, user: .set(.icon(.image("logo.png"))))
        var size = 10
        let write = {
            try Data(repeating: 0x42, count: size).write(to: logo)
            size += 1
        }
        let refreshed = try await Self.rewriting(write) {
            guard case .image(_, let token)? = await f.store.project(project.id)?.settings?.resolvedIcon else { return false }
            return !token.hasSuffix(":9")
        }
        #expect(refreshed)
        await f.manager.stopConfigWatcher()
    }

    @Test(.timeLimit(.minutes(3)))
    func deletingTheLocalFileDropsItsValues() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await Self.watchedProject(f)
        try FileManager.default.removeItem(at: f.repo.appending(path: ".percolator.local.json"))
        #expect(try await Self.eventually { await f.store.project(project.id)?.settings?[.tint].user == nil })
        await f.manager.stopConfigWatcher()
    }

    @Test(.timeLimit(.minutes(3)))
    func aBranchSwitchThatChangesTheSharedFileUpdatesTheSettings() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(##"{"appearance": {"tint": "#00000a"}}"##, to: ".percolator.json", in: f.repo)
        try await GitFixture.commitAll("shared a", in: f.repo)
        try await GitFixture.git(["checkout", "-b", "other"], in: f.repo)
        try GitFixture.write(##"{"appearance": {"tint": "#00000b"}}"##, to: ".percolator.json", in: f.repo)
        try await GitFixture.commitAll("shared b", in: f.repo)
        try await GitFixture.git(["checkout", "main"], in: f.repo)
        let project = try await Self.watchedProject(f)
        #expect(project.settings?[.tint].shared == .string("#00000A"))
        try await GitFixture.git(["checkout", "other"], in: f.repo)
        #expect(try await Self.eventually { await f.store.project(project.id)?.settings?[.tint].shared == .string("#00000B") })
        await f.manager.stopConfigWatcher()
    }

    /// The stream is a fake fired once after the edit (the real stream's delivery is covered above): the watcher's
    /// debounce, `configFilesChanged`, the refresh and the reconcile all run as in the daemon. A real stream here made the
    /// test time out under full-suite load: rewrites to re-trigger a dropped event kept restarting the debounce window.
    @Test(.timeLimit(.minutes(3)))
    func anExternalModelEditReconcilesARunningAgent() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let fake = FakeWatching()
        await f.manager.startConfigWatcher(watching: fake)
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "main", workspace: .root)).session
        try await AgentSettingsManagerTests.runTurn(
            f, session: session, extra: ["#control {}", "#control " + FakeLine.settingsResponse(model: "claude-sonnet-5", effort: nil)]
        )
        try GitFixture.write(##"{"agent": {"model": "sonnet"}}"##, to: ".percolator.local.json", in: f.repo)
        fake.fire()
        #expect(try await Self.eventually {
            AgentSettingsManagerTests.changeRequests(f.fake) == ["set_model sonnet", "get_settings"]
        })
        #expect(await f.store.project(project.id)?.settings?[.model].user == .string("sonnet"))
        #expect(try await Self.eventually { await f.store.session(session.id)?.agents[0].effective?.model == "claude-sonnet-5" })
        await f.manager.stopConfigWatcher()
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownBeginningBetweenRefreshAndReconcileSkipsTheReconcile() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "main", workspace: .root)).session
        try await AgentSettingsManagerTests.runTurn(f, session: session)
        await f.manager.setAfterConfigRefreshForTesting { [manager = f.manager] in await manager.beginShutdown() }
        try GitFixture.write(##"{"agent": {"model": "sonnet"}}"##, to: ".percolator.local.json", in: f.repo)
        await f.manager.configFilesChanged(project.id)
        // The refresh happened (the settings moved) but the agent was never touched.
        #expect(await f.store.project(project.id)?.settings?[.model].user == .string("sonnet"))
        #expect(AgentSettingsManagerTests.changeRequests(f.fake).isEmpty)
        await f.agents.stop([session.agents[0].id])
    }

    @Test func aDuplicateAddKeepsOneWatchAndAMissingPathNone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let fake = FakeWatching()
        await f.manager.startConfigWatcher(watching: fake)
        let first = try await f.manager.addProject(path: f.repo.path)
        let again = try await f.manager.addProject(path: f.repo.path)
        #expect(again.id == first.id)
        #expect(fake.started - fake.stopped == 1)
        await #expect(throws: ProtocolError.self) { try await f.manager.addProject(path: "/definitely/not/here") }
        #expect(fake.started - fake.stopped == 1)
        #expect(await f.manager.configWatcher?.watchedProjects == [first.id])
        await f.manager.stopConfigWatcher()
        #expect(fake.started == fake.stopped)
    }

    @Test func anAddWhoseSaveFailsLeavesNoWatchAndForgetsItsSettings() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let fake = FakeWatching()
        await f.manager.startConfigWatcher(watching: fake)
        let projects = f.paths.projectsRoot
        #expect(chmod(projects.path, 0o500) == 0)
        defer { chmod(projects.path, 0o700) }

        await #expect(throws: (any Error).self) { try await f.manager.addProject(path: f.repo.path) }
        #expect(fake.started == 1)
        #expect(fake.started - fake.stopped == 0)
        #expect(await f.manager.configWatcher?.watchedProjects.isEmpty == true)
        #expect(await f.manager.projectSettings.rememberedProjects.isEmpty)
        #expect(await f.store.projects.isEmpty)
        await f.manager.stopConfigWatcher()
    }

    @Test(.timeLimit(.minutes(3)))
    func updateSettingWithARealWatcherPublishesExactlyOneUpsert() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await Self.watchedProject(f)
        var events = f.hub.subscribe().makeAsyncIterator()
        _ = try await f.update(project, .tint, user: .set(.string("#000003")))
        // Past the debounce plus FSEvents latency, so the daemon's own write has been seen and refreshed to no change.
        try await Task.sleep(for: .milliseconds(1500))
        try await f.store.updateProject(project.id) { $0.name = "marker" }
        var upserts = 0
        while let event = await events.next() {
            guard case .projectUpserted(let upserted) = event.event, upserted.id == project.id else { continue }
            if upserted.name == "marker" { break }
            upserts += 1
        }
        #expect(upserts == 1)
        await f.manager.stopConfigWatcher()
    }

    @Test func stopConfigWatcherStopsEveryStream() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let fake = FakeWatching()
        _ = try await f.manager.addProject(path: f.repo.path)
        await f.manager.startConfigWatcher(watching: fake)
        #expect(fake.started == 1)
        // A project added later is watched too.
        let second = try await GitFixture.makeRepository(in: f.temp.url, name: "second")
        _ = try await f.manager.addProject(path: second.path)
        #expect(fake.started == 2)
        await f.manager.stopConfigWatcher()
        #expect(fake.stopped == 2)
    }

    /// Calls `write`, then polls `condition` every 200 ms, calling `write` again after 1 s, 2 s, 4 s, 8 s (then every
    /// 8 s) without it holding, until it holds or `limit` passes.
    static func rewriting(
        _ write: () throws -> Void, limit: Duration = .seconds(60), until condition: () async throws -> Bool
    ) async throws -> Bool {
        try write()
        var gap: Duration = .seconds(1)
        var next = ContinuousClock.now + gap
        return try await eventually(limit: limit) {
            if try await condition() { return true }
            if ContinuousClock.now >= next {
                try write()
                gap = min(gap * 2, .seconds(8))
                next = ContinuousClock.now + gap
            }
            return false
        }
    }

    /// Polls `condition` every 200 ms until it holds or `limit` passes.
    static func eventually(limit: Duration = .seconds(60), _ condition: () async throws -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(200))
        }
        return try await condition()
    }
}

/// Counts callbacks and waits on them by condition (see `FileWatcherTests`' `ChangeCounter`, #188).
private final class CallCounter: Sendable {
    private let calls = Atomic<Int>(0)

    var count: Int { calls.load(ordering: .relaxed) }

    func record() { calls.add(1, ordering: .relaxed) }

    /// Bounded by the test's time limit only (`waitFor`), not a wall-clock deadline a loaded machine could miss.
    func wait(past previous: Int) async -> Bool {
        await waitFor { count > previous }
    }

    /// Rewrites `url` until a callback arrives, with a doubling gap: each rewrite restarts the debounce window, so a fixed
    /// cadence shorter than an event's way to the callback under load would keep it from ever firing.
    func rewrite(_ url: URL, untilPast previous: Int, limit: Duration = .seconds(60)) async throws -> Bool {
        var attempt = 0
        let write = {
            try "{\"w\": \(attempt)}".write(to: url, atomically: true, encoding: .utf8)
            attempt += 1
        }
        return try await ProjectConfigWatcherTests.rewriting(write, limit: limit) { self.count > previous }
    }

    func staysQuiet(after write: () throws -> Void, window: Duration = .milliseconds(1500), attempts: Int = 3) async throws -> Bool {
        for _ in 0 ..< attempts {
            let baseline = try await settled()
            try write()
            try await Task.sleep(for: window)
            if count == baseline { return true }
        }
        return false
    }

    func settled(quiet: Duration = .seconds(1), limit: Duration = .seconds(30)) async throws -> Int {
        let deadline = ContinuousClock.now + limit
        var last = count
        repeat {
            try await Task.sleep(for: quiet)
            let now = count
            if now == last { return now }
            last = now
        } while ContinuousClock.now < deadline
        return last
    }
}
