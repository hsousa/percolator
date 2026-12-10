import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1282: a worktree session made from `HEAD` records what that names in the main checkout, and a
/// stored symbolic base (older rows) never reads as the worktree's own `HEAD`, which would make Session = Uncommitted.
@Suite(.timeLimit(.minutes(1))) struct WorktreeSessionBaseTests {
    private struct Rig {
        let f: ManagerFixture
        let service: DiffService
        let project: Project

        static func make() async throws -> Rig {
            let f = try await ManagerFixture.make()
            let service = DiffService(
                store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
                watches: SessionWatches(watching: FakeWatching()), debounce: .milliseconds(20), summaries: DiffSummaries()
            )
            let project = try await f.manager.addProject(path: f.repo.path)
            return Rig(f: f, service: service, project: project)
        }

        func worktree(baseRef: String? = nil) async throws -> (Session, URL) {
            let session = try await f.manager.createSession(
                SessionCreateParams(projectID: project.id, name: "wt", workspace: .newWorktree(branch: nil, baseRef: baseRef))
            ).session
            guard case let .worktree(path, _, _, _) = session.workspace else { throw CocoaError(.fileNoSuchFile) }
            return (session, URL(fileURLWithPath: path, isDirectory: true))
        }

        /// Rewrites the stored base as an older daemon left it.
        func store(baseRef: String?, for id: SessionID) async throws {
            try await f.store.updateSession(id) { session in
                guard case let .worktree(path, branch, _, owned) = session.workspace else { return }
                session.workspace = .worktree(path: path, branch: branch, baseRef: baseRef, owned: owned)
            }
        }

        /// Lands a commit adding `name` on `origin/main` only: the main checkout's `main` stays where it was.
        func landElsewhere(_ name: String) async throws {
            try await GitFixture.git(["switch", "-c", "elsewhere"], in: f.repo)
            try await GitFixture.commitFile(name, in: f.repo)
            try await GitFixture.git(["push", "origin", "elsewhere:main"], in: f.repo)
            try await GitFixture.git(["switch", "main"], in: f.repo)
        }

        /// Two commits on the session's branch and one uncommitted edit.
        func work(in worktree: URL) async throws -> [String] {
            try await GitFixture.commitFile("One.txt", in: worktree)
            try await GitFixture.commitFile("Two.txt", in: worktree)
            try GitFixture.write("dirty\n", to: "README.md", in: worktree)
            let log = try await GitFixture.git(["log", "--format=%H", "-2"], in: worktree)
            return log.split(whereSeparator: \.isNewline).map(String.init)
        }
    }

    private static func storedBase(_ session: Session) -> String? {
        guard case let .worktree(_, _, baseRef, _) = session.workspace else { return nil }
        return baseRef
    }

    // MARK: Create

    @Test func theDefaultBaseStoresTheDefaultBranch() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (session, _) = try await rig.worktree()
        #expect(Self.storedBase(session) == "main")
        await rig.f.store.flush()
        let row = try #require(try StateRows.session(rig.f.paths, session.id))
        #expect(Self.storedBase(row) == "main")
    }

    @Test func anExplicitHeadBaseStoresTheMainCheckoutsBranch() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try await GitFixture.git(["switch", "-c", "feature"], in: rig.f.repo)
        let (session, _) = try await rig.worktree(baseRef: "HEAD")
        #expect(Self.storedBase(session) == "feature")
    }

    @Test func aDetachedMainCheckoutStoresItsCommit() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try await GitFixture.git(["switch", "--detach"], in: rig.f.repo)
        let head = try await GitFixture.git(["rev-parse", "HEAD"], in: rig.f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
        let (session, _) = try await rig.worktree(baseRef: "HEAD")
        #expect(Self.storedBase(session) == head)
    }

    @Test func aNamedBaseIsStoredAsGiven() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (session, _) = try await rig.worktree(baseRef: "main")
        #expect(Self.storedBase(session) == "main")
    }

    /// `HEAD~1` and the like name a commit relative to the main checkout's `HEAD` now: stored as that commit.
    @Test(arguments: ["HEAD~1", "@~1", "HEAD^"])
    func aBaseRelativeToHeadStoresItsCommit(base: String) async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try await GitFixture.commitFile("Later.txt", in: rig.f.repo)
        let parent = try await GitFixture.git(["rev-parse", "HEAD~1"], in: rig.f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
        let (session, _) = try await rig.worktree(baseRef: base)
        #expect(Self.storedBase(session) == parent)
    }

    // MARK: Session scope

    @Test func theSessionScopeShowsTheBranchsWorkWithTheDefaultBase() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (session, worktree) = try await rig.worktree()
        let commits = try await rig.work(in: worktree)
        let (summary, events) = try await rig.service.subscribe(session.id, scope: .session)
        #expect(summary.files.map(\.path) == ["One.txt", "README.md", "Two.txt"])
        #expect(summary.commits?.map(\.sha) == commits)
        withExtendedLifetime(events) {}
    }

    /// Work landed on `origin/main` (pushed `<sha>:main`, a PR merged remotely) while the local `main` stayed behind: a
    /// branch rebased onto it shows only its own commits, not the landed ones between the two.
    @Test func commitsOnTheBasesUpstreamAreNotTheSessions() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try await GitFixture.addOrigin(to: rig.f.repo)
        let (session, worktree) = try await rig.worktree()
        try await GitFixture.commitFile("Mine.txt", in: worktree)
        try await rig.landElsewhere("Other.txt")
        try await GitFixture.git(["rebase", "origin/main"], in: worktree)
        let mine = try await GitFixture.git(["rev-parse", "HEAD"], in: worktree).trimmingCharacters(in: .whitespacesAndNewlines)

        let (summary, events) = try await rig.service.subscribe(session.id, scope: .session)
        #expect(summary.files.map(\.path) == ["Mine.txt"])
        #expect(summary.commits?.map(\.sha) == [mine])
        withExtendedLifetime(events) {}
    }

    // MARK: Older rows

    @Test func aStoredHeadBaseBecomesTheDefaultBranchAtStartup() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (session, worktree) = try await rig.worktree()
        try await rig.store(baseRef: "HEAD", for: session.id)
        let commits = try await rig.work(in: worktree)
        // Before: the worktree's own HEAD, so Session = Uncommitted.
        do {
            let (summary, events) = try await rig.service.subscribe(session.id, scope: .session)
            #expect(summary.files.map(\.path) == ["README.md"])
            withExtendedLifetime(events) {}
        }
        #expect(await waitFor { await rig.service.watchCount() == 0 })

        await rig.f.manager.recordSymbolicWorktreeBases()
        let stored = try #require(await rig.f.store.session(session.id))
        #expect(Self.storedBase(stored) == "main")
        await rig.f.store.flush()
        let row = try #require(try StateRows.session(rig.f.paths, session.id))
        #expect(Self.storedBase(row) == "main")
        let (summary, events) = try await rig.service.subscribe(session.id, scope: .session)
        #expect(summary.files.map(\.path) == ["One.txt", "README.md", "Two.txt"])
        #expect(summary.commits?.map(\.sha) == commits)
        withExtendedLifetime(events) {}
    }

    @Test func withoutALocalDefaultBranchTheRemotesIsUsed() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (session, _) = try await rig.worktree()
        try await rig.store(baseRef: "HEAD", for: session.id)
        try await GitFixture.addOrigin(to: rig.f.repo)
        try await GitFixture.git(["remote", "set-head", "origin", "main"], in: rig.f.repo)
        try await GitFixture.git(["branch", "-m", "main", "trunk"], in: rig.f.repo)
        await rig.f.manager.recordSymbolicWorktreeBases()
        #expect(try Self.storedBase(#require(await rig.f.store.session(session.id))) == "origin/main")
    }

    /// No default branch (`develop`, no remote): the main checkout's branch.
    @Test func withoutADefaultBranchTheMainCheckoutsBranchIsUsed() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (session, _) = try await rig.worktree()
        try await rig.store(baseRef: "HEAD", for: session.id)
        try await GitFixture.git(["branch", "-m", "main", "develop"], in: rig.f.repo)
        await rig.f.manager.recordSymbolicWorktreeBases()
        #expect(try Self.storedBase(#require(await rig.f.store.session(session.id))) == "develop")
    }

    /// Made while the main checkout was on a feature branch it still is on: that branch, not `main` (whose base would
    /// count the feature's commits as the session's).
    @Test func aRowMadeFromAFeatureBranchKeepsThatBranch() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        try await GitFixture.git(["switch", "-c", "feature/x"], in: rig.f.repo)
        try await GitFixture.commitFile("Feature.txt", in: rig.f.repo)
        let (session, worktree) = try await rig.worktree(baseRef: "HEAD")
        try await rig.store(baseRef: "HEAD", for: session.id)
        try await GitFixture.commitFile("Mine.txt", in: worktree)
        await rig.f.manager.recordSymbolicWorktreeBases()
        #expect(try Self.storedBase(#require(await rig.f.store.session(session.id))) == "feature/x")
    }

    /// The main checkout moved to an unrelated feature since: the default branch, which shares more of the session's
    /// history.
    @Test func aRowFromMainKeepsMainWhenTheCheckoutMovedOn() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (session, worktree) = try await rig.worktree()
        try await rig.store(baseRef: "HEAD", for: session.id)
        try await GitFixture.commitFile("Mine.txt", in: worktree)
        try await GitFixture.git(["switch", "-c", "feature/y"], in: rig.f.repo)
        try await GitFixture.commitFile("Y.txt", in: rig.f.repo)
        await rig.f.manager.recordSymbolicWorktreeBases()
        #expect(try Self.storedBase(#require(await rig.f.store.session(session.id))) == "main")
    }

    @Test func withNoBranchToUseAStoredHeadIsKept() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (session, _) = try await rig.worktree()
        try await rig.store(baseRef: "HEAD", for: session.id)
        try await GitFixture.git(["switch", "--detach"], in: rig.f.repo)
        try await GitFixture.git(["branch", "-m", "main", "trunk"], in: rig.f.repo)
        await rig.f.manager.recordSymbolicWorktreeBases()
        #expect(try Self.storedBase(#require(await rig.f.store.session(session.id))) == "HEAD")
    }

    /// Two older rows of one project: the project's branches are read once, both rows rewritten.
    @Test func everyOlderRowOfAProjectIsRewritten() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (first, _) = try await rig.worktree()
        let (second, _) = try await rig.worktree()
        try await rig.store(baseRef: "HEAD", for: first.id)
        try await rig.store(baseRef: "@", for: second.id)
        await rig.f.manager.recordSymbolicWorktreeBases()
        #expect(try Self.storedBase(#require(await rig.f.store.session(first.id))) == "main")
        #expect(try Self.storedBase(#require(await rig.f.store.session(second.id))) == "main")
    }

    @Test func aStoredBaseRelativeToHeadIsRewrittenToo() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (session, _) = try await rig.worktree()
        try await rig.store(baseRef: "HEAD~1", for: session.id)
        await rig.f.manager.recordSymbolicWorktreeBases()
        #expect(try Self.storedBase(#require(await rig.f.store.session(session.id))) == "main")
    }

    /// A nil base marks the person's branch (never deleted, `Sessions/AGENTS.md`): it stays nil.
    @Test func aNilBaseIsLeftAlone() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (session, _) = try await rig.worktree()
        try await rig.store(baseRef: nil, for: session.id)
        await rig.f.manager.recordSymbolicWorktreeBases()
        let stored = try #require(await rig.f.store.session(session.id))
        guard case let .worktree(_, _, baseRef, _) = stored.workspace else { Issue.record("expected worktree"); return }
        #expect(baseRef == nil)
    }
}
