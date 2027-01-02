import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// `ProjectConfigWatcher` (#248): one stream per git project root, filtered to the two config files, 200 ms debounce;
/// a change refreshes the project's settings and reconciles its running agents.
@Suite(.timeLimit(.minutes(5))) struct ProjectConfigWatcherTests {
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

    /// What a project's name and icon are read from has its own stream and a longer quiet window (#1729).
    @Test(.timeLimit(.minutes(1)))
    func identityChangesAreReportedOnTheirOwn() async throws {
        let fake = FakeWatching(), clock = ManualClock()
        let (calls, continuation) = AsyncStream.makeStream(of: ProjectID.self)
        let icons = IconWatchPaths()
        let watcher = ProjectConfigWatcher(
            watching: fake, clock: clock, iconPaths: icons, identityDebounce: .seconds(5), onIdentityChange: { continuation.yield($0) }
        ) { _ in Issue.record("no config file changed") }
        // Git or not.
        let project = Self.project(at: "/tmp/ptr-identity", git: false)
        let root = URL(fileURLWithPath: project.path).canonicalized.path
        await watcher.watch(project)
        #expect(fake.started == 2)
        #expect(fake.fire(path: root + "/README.md") == 0)
        #expect(fake.fire(path: root + "/package.json") == 1)
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(4999))
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .milliseconds(1))
        var iterator = calls.makeAsyncIterator()
        #expect(await iterator.next() == project.id)
        // The icon in use counts whatever its name.
        icons.set(project.id, path: "art/x.png", root: URL(fileURLWithPath: root))
        #expect(fake.fire(path: root + "/art/x.png") == 1)
        await clock.waitForSleepers(1)
        await watcher.unwatch(project.id)
        #expect(fake.stopped == 2)
        #expect(clock.sleeperCount == 0)
    }

    @Test func eachProjectIsWatchedOnce() async {
        let fake = FakeWatching()
        let watcher = ProjectConfigWatcher(watching: fake) { _ in }
        // A non-git project is watched too, for its `.git` appearing.
        await watcher.watch(Self.project(git: false))
        #expect(fake.started == 1)
        await watcher.stopAll()
        #expect(fake.stopped == 1)
        let a = Self.project(at: "/tmp/a"), b = Self.project(at: "/tmp/b")
        await watcher.watch(a)
        await watcher.watch(a)
        await watcher.watch(b)
        #expect(fake.started == 3)
        #expect(await watcher.watchedProjects == [a.id, b.id])
        await watcher.stopAll()
        #expect(fake.stopped == 3)
        #expect(await watcher.watchedProjects.isEmpty)
    }

    @Test func gitMarkerIsOnlyRootDotGit() {
        #expect(ProjectConfigWatcher.isGitMarker("/tmp/p/.git", root: "/tmp/p"))
        #expect(!ProjectConfigWatcher.isGitMarker("/tmp/p/sub/.git", root: "/tmp/p"))
        #expect(!ProjectConfigWatcher.isGitMarker("/tmp/p/.gitignore", root: "/tmp/p"))
    }

    @Test func aRefusedWatchIsNotKept() async {
        let watcher = ProjectConfigWatcher(watching: RefusingWatching()) { _ in }
        await watcher.watch(Self.project())
        #expect(await watcher.watchedProjects.isEmpty)
    }

    /// The config files stay watched when only the name and icon's stream can't start.
    @Test func aRefusedIdentityWatchLeavesTheConfigWatch() async {
        let fake = FakeWatching()
        let watcher = ProjectConfigWatcher(watching: RefusingWatching(after: fake), onIdentityChange: { _ in }) { _ in }
        let project = Self.project()
        await watcher.watch(project)
        #expect(await watcher.watchedProjects == [project.id])
        await watcher.unwatch(project.id)
        #expect(fake.stopped == 1)
    }

    // MARK: Real FSEvents

    /// The real stream reaches the callback for both config files, never for another file, and stops on unwatch. The only
    /// test on real FSEvents: the settings pipeline above it runs on `FakeWatching`. How a burst coalesces is
    /// `aBurstOfEventsBecomesOneCallbackAfterTheDebounce`'s (fake stream, manual clock; an exact count here flaked, #496).
    /// Every positive check goes through `FSEventsWait` (rewrites until a callback lands, judged against a second,
    /// unfiltered stream on the same root): the stream starts asynchronously, and under a loaded full Core run fseventsd
    /// drops changes outright or delivers nothing for a minute (#563, #588, #655). A check that returns false has
    /// recorded why and ends the test.
    @Test(.timeLimit(.minutes(5)))
    func realStreamReportsBothConfigFilesIgnoresOtherFilesAndStopsOnUnwatch() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let calls = WatchCounter()
        let watcher = ProjectConfigWatcher(watching: FSEventsWatching(latency: 0.05)) { _ in calls.record() }
        let project = Self.project(at: repo.path)
        await watcher.watch(project)
        let local = repo.appending(path: ".percolator.local.json")
        let raw = await RawFSEvents(repo)
        defer { raw.stop() }
        // Atomic saves (temp file + rename) of the local file report.
        guard try await calls.reports(rewriting: local, past: 0, witness: raw) else { return }

        // In-place writes report too.
        guard try await calls.reports(rewriting: local, past: calls.settled(), atomically: false, witness: raw) else { return }

        // Another file under the root: nothing.
        #expect(try await calls.staysQuiet { try GitFixture.write("x\n", to: "README.md", in: repo) })

        // The shared file counts too.
        let shared = repo.appending(path: ".percolator.json")
        guard try await calls.reports(rewriting: shared, past: calls.settled(), witness: raw) else { return }

        await watcher.unwatch(project.id)
        #expect(try await calls.staysQuiet { try GitFixture.write("{\"n\": 9}\n", to: ".percolator.local.json", in: repo) })
    }

    // MARK: Through SessionManager

    /// Starts the manager's watcher on `FakeWatching`, adds the fixture's repo and writes `tint` to its local file,
    /// reported like FSEvents would. The pipeline tests fire the event themselves: real FSEvents can drop a change
    /// outright under a loaded full run (#563); its delivery is `realStreamReportsBothConfigFiles…`'s.
    static func watchedProject(_ f: ManagerFixture, tint: String = "#000001") async throws -> (Project, FakeWatching) {
        let fake = FakeWatching()
        await f.manager.startConfigWatcher(watching: fake)
        let project = try await f.manager.addProject(path: f.repo.path)
        try GitFixture.write(#"{"appearance": {"tint": "\#(tint)"}}"#, to: localFile, in: f.repo)
        #expect(await report(localFile, f, fake))
        #expect(await waitFor { await f.store.project(project.id)?.settings?[.tint].user == .string(tint) })
        return (try #require(await f.store.project(project.id)), fake)
    }

    static let localFile = ".percolator.local.json"

    /// Reports `name` (relative to the repo) changing, as FSEvents does (canonical path), through the watcher's own
    /// filter, and waits until the refresh it causes has started reading the files. False when the filter dropped it.
    static func report(_ name: String, _ f: ManagerFixture, _ fake: FakeWatching) async -> Bool {
        let before = await f.manager.projectSettings.resolveCount
        guard fake.fire(path: f.repo.canonicalized.appending(path: name).path) > 0 else { return false }
        return await waitFor { await f.manager.projectSettings.resolveCount > before }
    }

    /// Counts `project`'s `project.upserted` events until a marker rename queued behind every refresh started so far.
    static func upsertsBeforeMarker(
        _ events: inout AsyncStream<SequencedEvent>.Iterator, _ f: ManagerFixture, _ project: Project
    ) async throws -> Int {
        try await f.manager.projectSettings.update(project.id) { $0.name = "marker" }
        var upserts = 0
        while let event = await events.next() {
            guard case .projectUpserted(let upserted) = event.event, upserted.id == project.id else { continue }
            if upserted.name == "marker" { break }
            upserts += 1
        }
        return upserts
    }

    @Test(.timeLimit(.minutes(1)))
    func anExternalEditPublishesExactlyOneUpsertWithTheNewSettings() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (project, fake) = try await Self.watchedProject(f)
        var events = f.hub.subscribe().makeAsyncIterator()
        try GitFixture.write(##"{"appearance": {"tint": "#000002"}}"##, to: Self.localFile, in: f.repo)
        #expect(await Self.report(Self.localFile, f, fake))
        var upserts = 0
        while let event = await events.next() {
            guard case .projectUpserted(let upserted) = event.event, upserted.id == project.id else { continue }
            upserts += 1
            if upserted.settings?[.tint].user == .string("#000002") { break }
        }
        #expect(upserts == 1)
        // A late duplicate event (an atomic save's rename) refreshes again but changes nothing: no second upsert.
        #expect(await Self.report(Self.localFile, f, fake))
        #expect(try await Self.upsertsBeforeMarker(&events, f, project) == 0)
        await f.manager.stopConfigWatcher()
    }

    /// Editing the resolved icon image (no config file touched) refreshes the project: a new token, live (#133).
    @Test(.timeLimit(.minutes(1)))
    func editingTheResolvedIconImageRefreshesTheToken() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (project, fake) = try await Self.watchedProject(f)
        let logo = f.repo.appending(path: "logo.png")
        try Data(repeating: 0x41, count: 9).write(to: logo)
        _ = try await f.update(project, .icon, user: .set(.icon(.image("logo.png"))))
        try Data(repeating: 0x42, count: 10).write(to: logo)
        // Another image under the root isn't watched.
        #expect(fake.fire(path: f.repo.canonicalized.appending(path: "shots/other.png").path) == 0)
        #expect(await Self.report("logo.png", f, fake))
        #expect(await waitFor {
            guard case .image(_, let token)? = await f.store.project(project.id)?.settings?.resolvedIcon else { return false }
            return !token.hasSuffix(":9")
        })
        await f.manager.stopConfigWatcher()
    }

    @Test(.timeLimit(.minutes(1)))
    func deletingTheLocalFileDropsItsValues() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (project, fake) = try await Self.watchedProject(f)
        try FileManager.default.removeItem(at: f.repo.appending(path: Self.localFile))
        #expect(await Self.report(Self.localFile, f, fake))
        #expect(await waitFor { await f.store.project(project.id)?.settings?[.tint].user == nil })
        await f.manager.stopConfigWatcher()
    }

    @Test(.timeLimit(.minutes(1)))
    func aBranchSwitchThatChangesTheSharedFileUpdatesTheSettings() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(##"{"appearance": {"tint": "#00000a"}}"##, to: ".percolator.json", in: f.repo)
        try await GitFixture.commitAll("shared a", in: f.repo)
        try await GitFixture.git(["checkout", "-b", "other"], in: f.repo)
        try GitFixture.write(##"{"appearance": {"tint": "#00000b"}}"##, to: ".percolator.json", in: f.repo)
        try await GitFixture.commitAll("shared b", in: f.repo)
        try await GitFixture.git(["checkout", "main"], in: f.repo)
        let (project, fake) = try await Self.watchedProject(f)
        #expect(project.settings?[.tint].shared == .string("#00000A"))
        try await GitFixture.git(["checkout", "other"], in: f.repo)
        #expect(await Self.report(".percolator.json", f, fake))
        #expect(await waitFor { await f.store.project(project.id)?.settings?[.tint].shared == .string("#00000B") })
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
        // Its config files, and what its name and icon are read from.
        #expect(fake.started - fake.stopped == 2)
        await #expect(throws: ProtocolError.self) { try await f.manager.addProject(path: "/definitely/not/here") }
        #expect(fake.started - fake.stopped == 2)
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
        #expect(fake.started == 2)
        #expect(fake.started - fake.stopped == 0)
        #expect(await f.manager.configWatcher?.watchedProjects.isEmpty == true)
        #expect(await f.manager.projectSettings.rememberedProjects.isEmpty)
        #expect(await f.store.projects.isEmpty)
        await f.manager.stopConfigWatcher()
    }

    @Test(.timeLimit(.minutes(1)))
    func updateSettingWithAWatcherPublishesExactlyOneUpsert() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (project, fake) = try await Self.watchedProject(f)
        var events = f.hub.subscribe().makeAsyncIterator()
        _ = try await f.update(project, .tint, user: .set(.string("#000003")))
        // The watcher sees the daemon's own write and refreshes to no change.
        #expect(await Self.report(Self.localFile, f, fake))
        #expect(try await Self.upsertsBeforeMarker(&events, f, project) == 1)
        await f.manager.stopConfigWatcher()
    }

    @Test func stopConfigWatcherStopsEveryStream() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let fake = FakeWatching()
        _ = try await f.manager.addProject(path: f.repo.path)
        await f.manager.startConfigWatcher(watching: fake)
        #expect(fake.started == 2)
        // A project added later is watched too.
        let second = try await GitFixture.makeRepository(in: f.temp.url, name: "second")
        _ = try await f.manager.addProject(path: second.path)
        #expect(fake.started == 4)
        await f.manager.stopConfigWatcher()
        #expect(fake.stopped == 4)
    }

    /// Polls `condition` until it holds (`waitFor`: bounded by the test's time limit).
    static func eventually(_ condition: () async throws -> Bool) async throws -> Bool {
        try await waitFor(condition)
    }
}
