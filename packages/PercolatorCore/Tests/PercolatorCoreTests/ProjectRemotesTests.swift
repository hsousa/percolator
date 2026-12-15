import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Holds remotes reads until opened; counts who waits. A cancelled waiter (a time limit) opens it.
private actor RemotesGate {
    private var opened = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private(set) var waiters = 0
    func wait() async {
        if opened { return }
        waiters += 1
        await withTaskCancellationHandler {
            await withCheckedContinuation { held.append($0) }
        } onCancel: {
            Task { await self.open() }
        }
    }
    func open() {
        opened = true
        for waiter in held { waiter.resume() }
        held = []
    }
}

/// #1411: the daemon reads each git project's remotes (live, never persisted) on add, at start and when the repository's
/// `.git/config` changes.
@Suite(.timeLimit(.minutes(5))) struct ProjectRemotesTests {
    static func addRemote(_ name: String, _ url: String, in f: ManagerFixture) async throws {
        try await GitFixture.git(["remote", "add", name, url], in: f.repo)
    }

    /// Reports `.git/config` changing through the watcher's own filter and waits until the refresh it causes started.
    static func reportConfig(_ f: ManagerFixture, _ fake: FakeWatching) async -> Bool {
        await ProjectConfigWatcherTests.report(".git/config", f, fake)
    }

    @Test func onlyTheRootsGitConfigCounts() {
        let root = "/private/var/folders/x/repo"
        #expect(ProjectConfigWatcher.isRemoteConfig("/private/var/folders/x/repo/.git/config", root: root))
        #expect(ProjectConfigWatcher.isRemoteConfig("/var/folders/x/repo/.git/config", root: root))
        #expect(!ProjectConfigWatcher.isRemoteConfig("/private/var/folders/x/repo/.git/config.lock", root: root))
        #expect(!ProjectConfigWatcher.isRemoteConfig("/private/var/folders/x/repo/.git/HEAD", root: root))
        #expect(!ProjectConfigWatcher.isRemoteConfig("/private/var/folders/x/repo/config", root: root))
        #expect(!ProjectConfigWatcher.isRemoteConfig("/private/var/folders/x/repo/sub/.git/config", root: root))
        #expect(!ProjectConfigWatcher.isRemoteConfig("/private/var/folders/x/other/.git/config", root: root))
    }

    @Test(.timeLimit(.minutes(1)))
    func addingAProjectReadsEveryRemote() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try await Self.addRemote("origin", "git@github.com:me/snout.git", in: f)
        try await Self.addRemote("upstream", "https://github.com/org/snout", in: f)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.remotes == [
            GitRemote(name: "origin", url: "git@github.com:me/snout.git"), GitRemote(name: "upstream", url: "https://github.com/org/snout"),
        ])
    }

    @Test(.timeLimit(.minutes(1)))
    func aRepositoryWithoutRemotesHasAnEmptyListAndAFolderNone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        #expect(try await f.manager.addProject(path: f.repo.path).remotes == [])
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(try await f.manager.addProject(path: folder.path).remotes == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRemoteWithSeveralURLsListsEachAndOverlongOnesAreDropped() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try await Self.addRemote("origin", "git@github.com:me/snout.git", in: f)
        try await GitFixture.git(["config", "--add", "remote.origin.url", "https://gitlab.com/me/snout"], in: f.repo)
        let long = "https://example.com/" + String(repeating: "a", count: GitRemote.maxURLLength)
        try await Self.addRemote("long", long, in: f)
        try await Self.addRemote("dotted.name", "o/r", in: f)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.remotes == [
            GitRemote(name: "origin", url: "git@github.com:me/snout.git"), GitRemote(name: "origin", url: "https://gitlab.com/me/snout"),
            GitRemote(name: "dotted.name", url: "o/r"),
        ])
    }

    @Test(.timeLimit(.minutes(1)))
    func atMostMaxPerProjectRemotesAreKept() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        for index in 0..<(GitRemote.maxPerProject + 3) {
            try await GitFixture.git(["config", "--add", "remote.r.url", "o/r\(index)"], in: f.repo)
        }
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.remotes?.count == GitRemote.maxPerProject)
        #expect(project.remotes?.first == GitRemote(name: "r", url: "o/r0"))
    }

    @Test(.timeLimit(.minutes(1)))
    func editingGitConfigRefreshesTheRemotes() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (project, fake) = try await ProjectConfigWatcherTests.watchedProject(f)
        #expect(project.remotes == [])
        try await Self.addRemote("origin", "git@github.com:me/snout.git", in: f)
        #expect(await Self.reportConfig(f, fake))
        #expect(await waitFor { await f.store.project(project.id)?.remotes == [GitRemote(name: "origin", url: "git@github.com:me/snout.git")] })
        try await GitFixture.git(["remote", "rename", "origin", "mine"], in: f.repo)
        #expect(await Self.reportConfig(f, fake))
        #expect(await waitFor { await f.store.project(project.id)?.remotes == [GitRemote(name: "mine", url: "git@github.com:me/snout.git")] })
        try await GitFixture.git(["remote", "remove", "mine"], in: f.repo)
        #expect(await Self.reportConfig(f, fake))
        #expect(await waitFor { await f.store.project(project.id)?.remotes == [] })
        await f.manager.stopConfigWatcher()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRemoteChangePublishesAnUpsertCarryingIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (project, fake) = try await ProjectConfigWatcherTests.watchedProject(f)
        var events = f.hub.subscribe().makeAsyncIterator()
        try await Self.addRemote("origin", "o/r", in: f)
        #expect(await Self.reportConfig(f, fake))
        while let event = await events.next() {
            guard case .projectUpserted(let upserted) = event.event, upserted.id == project.id else { continue }
            if upserted.remotes == [GitRemote(name: "origin", url: "o/r")] { break }
        }
        await f.manager.stopConfigWatcher()
    }

    @Test(.timeLimit(.minutes(1)))
    func remotesAreNeverStoredAndAreReadAgainAtStart() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try await Self.addRemote("origin", "o/r", in: f)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.remotes?.count == 1)
        // A persisted edit keeps the live remotes in memory and leaves them out of the row.
        _ = try await f.store.updateProject(project.id) { $0.name = "Renamed" }
        #expect(await f.store.project(project.id)?.remotes?.count == 1)
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        try await reloaded.load()
        #expect(try #require(await reloaded.project(project.id)).remotes == nil)
        // Daemon start reads them again (`refreshAllSettings`), picking up a remote added while it was down.
        await f.store.setRemotes(project.id, nil)
        try await Self.addRemote("upstream", "u/r", in: f)
        await f.manager.refreshAllSettings()
        #expect(await f.store.project(project.id)?.remotes == [GitRemote(name: "origin", url: "o/r"), GitRemote(name: "upstream", url: "u/r")])
    }

    @Test(.timeLimit(.minutes(1)))
    func aFolderThatBecomesARepositoryGetsItsRemotes() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "later", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: folder.path)
        #expect(project.remotes == nil)
        try await GitFixture.git(["init", "-q"], in: folder)
        try await GitFixture.git(["remote", "add", "origin", "o/r"], in: folder)
        await f.manager.adoptGitIfNeeded(project.id)
        #expect(await f.store.project(project.id)?.remotes == [GitRemote(name: "origin", url: "o/r")])
    }

    /// A config git can't read (a broken edit mid-save) keeps the last remotes instead of dropping them.
    @Test(.timeLimit(.minutes(1)))
    func anUnreadableConfigKeepsTheLastRemotes() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try await Self.addRemote("origin", "o/r", in: f)
        let project = try await f.manager.addProject(path: f.repo.path)
        let config = f.repo.appending(path: ".git/config")
        let good = try Data(contentsOf: config)
        try Data("[remote \"origin\"\n\turl = \"unterminated\n[[[".utf8).write(to: config)
        await f.manager.refreshRemotes(project.id)
        #expect(await f.store.project(project.id)?.remotes == [GitRemote(name: "origin", url: "o/r")])
        try good.write(to: config)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRemovedProjectIsNotRepublished() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.removeProject(project.id, removeWorktrees: false, force: false)
        await f.manager.refreshRemotes(project.id)
        #expect(await f.store.project(project.id) == nil)
        #expect(await !f.store.setRemotes(project.id, []))
    }

    /// A token in an https remote never leaves the host; `insteadOf` shorthands read as the URL git dials.
    @Test(.timeLimit(.minutes(1)))
    func remotesDropCredentialsAndFollowInsteadOf() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try await Self.addRemote("origin", "https://x-access-token:ghp_abc@github.com/acme/demo.git", in: f)
        try await Self.addRemote("short", "gh:acme/tool", in: f)
        try await GitFixture.git(["config", "url.git@github.com:.insteadOf", "gh:"], in: f.repo)
        try await GitFixture.git(["config", "url.git@github.com:acme-longer/.insteadOf", "gh:acme/"], in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.remotes == [
            GitRemote(name: "origin", url: "https://github.com/acme/demo.git"),
            GitRemote(name: "short", url: "git@github.com:acme-longer/tool"),
        ])
    }

    /// Two reads overlapping across the git call: the older one finishing last never applies its stale remotes.
    @Test(.timeLimit(.minutes(1)))
    func anOlderReadFinishingLastNeverApplies() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try await Self.addRemote("origin", "o/old", in: f)
        let project = try await f.manager.addProject(path: f.repo.path)
        let gate = RemotesGate()
        await f.manager.setAfterRemotesReadForTesting { _ in await gate.wait() }
        let older = Task { await f.manager.refreshRemotes(project.id) }
        #expect(await waitFor { await gate.waiters == 1 })
        await f.manager.setAfterRemotesReadForTesting(nil)
        try await GitFixture.git(["remote", "set-url", "origin", "o/new"], in: f.repo)
        await f.manager.refreshRemotes(project.id)
        #expect(await f.store.project(project.id)?.remotes == [GitRemote(name: "origin", url: "o/new")])
        await gate.open()
        await older.value
        #expect(await f.store.project(project.id)?.remotes == [GitRemote(name: "origin", url: "o/new")])
    }
}
