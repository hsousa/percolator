import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1154: a session's diff in its two live scopes, its commit list, one commit's diff, and the start a root session
/// records.
@Suite(.timeLimit(.minutes(1))) struct DiffScopeServiceTests {
    private struct Rig {
        let f: ManagerFixture
        let watching: FakeWatching
        let service: DiffService
        let summaries: DiffSummaries

        static func make(recordConversations: Bool = false) async throws -> Rig {
            let f = try await ManagerFixture.make(recordConversations: recordConversations)
            let watching = FakeWatching()
            let summaries = DiffSummaries()
            let service = DiffService(
                store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
                watches: SessionWatches(watching: watching), debounce: .milliseconds(20), summaries: summaries
            )
            return Rig(f: f, watching: watching, service: service, summaries: summaries)
        }

        func head() async throws -> String {
            try await GitFixture.git(["rev-parse", "HEAD"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func code(_ body: () async throws -> some Any) async -> ProtocolError.Code? {
        do { _ = try await body(); return nil } catch let error as ProtocolError { return error.code } catch { return nil }
    }

    // MARK: Start

    @Test func aRootSessionRecordsTheHeadItStartedAt() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        #expect(session.startHead == (try await rig.head()))
        // Kept across a restart: it is part of the stored session.
        await rig.f.store.flush()
        #expect(try StateRows.session(rig.f.paths, session.id)?.startHead == session.startHead)
    }

    @Test func aRootSessionInARepositoryWithoutCommitsRecordsNothing() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let fresh = rig.f.temp.url.appending(path: "fresh", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        try await GitFixture.git(["init", "-b", "main"], in: fresh)
        let project = try await rig.f.manager.addProject(path: fresh.path)
        let session = try await rig.f.rootSession(in: project.id)
        #expect(session.startHead == nil)
    }

    @Test func aForkIntoTheRootKeepsItsSourcesStart() async throws {
        let rig = try await Rig.make(recordConversations: true)
        defer { rig.f.temp.remove() }
        let source = try await rig.f.rootSession()
        try await rig.f.installForkSource(source)
        rig.f.recordForkSourceRows(source)
        try await GitFixture.commitFile("Later.txt", in: rig.f.repo)

        let fork = try await rig.f.fork(source).session
        #expect(fork.startHead == source.startHead)
    }

    // MARK: Scopes

    @Test func theSessionScopeShowsCommittedWorkAndUncommittedOnlyTheWorkTree() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        try await GitFixture.commitFile("Committed.txt", in: rig.f.repo)
        let commit = try await rig.head()
        try GitFixture.write("dirty\n", to: "README.md", in: rig.f.repo)

        let (whole, wholeEvents) = try await rig.service.subscribe(session.id, scope: .session)
        let (uncommitted, uncommittedEvents) = try await rig.service.subscribe(session.id, scope: .uncommitted)
        #expect(await rig.service.watchCount() == 2)
        #expect(whole.files.map(\.path) == ["Committed.txt", "README.md"])
        #expect(whole.scope == nil)
        #expect(whole.base == String(try #require(session.startHead).prefix(7)))
        #expect(uncommitted.files.map(\.path) == ["README.md"])
        #expect(uncommitted.scope == .uncommitted)
        #expect(uncommitted.base == "HEAD")
        // Both carry the session's commits, so the menu works from either.
        #expect(whole.commits?.map(\.sha) == [commit])
        #expect(uncommitted.commits?.map(\.sha) == [commit])

        // Hunks come from the scope's own base.
        let wide = try await rig.service.file(session.id, path: "README.md", target: .live(.session))
        let narrow = try await rig.service.file(session.id, path: "README.md", target: .live(.uncommitted))
        #expect(wide.hunks.flatMap(\.lines).count == narrow.hunks.flatMap(\.lines).count)
        #expect(await code { try await rig.service.file(session.id, path: "Committed.txt", target: .live(.uncommitted)) } == .notFound)
        #expect(try await rig.service.file(session.id, path: "Committed.txt", target: .live(.session)).hunks.isEmpty == false)

        // A new commit reaches both streams' lists.
        try await GitFixture.commitAll("second", in: rig.f.repo)
        rig.watching.fire()
        var wholeIterator = wholeEvents.makeAsyncIterator()
        var uncommittedIterator = uncommittedEvents.makeAsyncIterator()
        #expect(try #require(await wholeIterator.next()).commits?.count == 2)
        let next = try #require(await uncommittedIterator.next())
        #expect(next.commits?.count == 2)
        #expect(next.files.isEmpty)
    }

    /// The sidebar's +/− (`GitStatusService`, #728) are a root session's uncommitted changes: every watch marks the
    /// session watched, only the uncommitted one gives its files (a worktree's session scope is its own base already).
    @Test func onlyTheRootsUncommittedWatchGivesTheSidebarItsFiles() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        try await GitFixture.commitFile("Committed.txt", in: rig.f.repo)
        do {
            let (whole, wholeEvents) = try await rig.service.subscribe(session.id, scope: .session)
            #expect(rig.summaries.summary(session.id) == whole)
            #expect(rig.summaries.files(session.id, baseRef: "HEAD") == nil)
            let (uncommitted, events) = try await rig.service.subscribe(session.id, scope: .uncommitted)
            #expect(rig.summaries.files(session.id, baseRef: "HEAD") == uncommitted.files)
            withExtendedLifetime((wholeEvents, events)) {}
        }
        // Both gone: nothing marks it watched.
        #expect(await waitFor { await rig.service.watchCount() == 0 })
        #expect(rig.summaries.summary(session.id) == nil)
    }

    @Test func forgettingTheSessionEndsEveryScope() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        let (_, wholeEvents) = try await rig.service.subscribe(session.id, scope: .session)
        let (_, events) = try await rig.service.subscribe(session.id, scope: .uncommitted)
        await rig.service.forget([session.id])
        #expect(await rig.service.watchCount() == 0)
        var first = wholeEvents.makeAsyncIterator()
        var second = events.makeAsyncIterator()
        #expect(await first.next() == nil)
        #expect(await second.next() == nil)
    }

    // MARK: Commits

    @Test func aListedCommitAnswersWithItsOwnChanges() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        try GitFixture.write("v1\n", to: "A.txt", in: rig.f.repo)
        try await GitFixture.commitAll("add A", in: rig.f.repo)
        let commit = try await rig.head()
        try GitFixture.write("v2\n", to: "A.txt", in: rig.f.repo)

        let summary = try await rig.service.commit(session.id, sha: commit)
        #expect(summary.commit == commit)
        #expect(summary.commits == nil)
        #expect(summary.files.map(\.path) == ["A.txt"])
        #expect(summary.files.first?.status == .added)

        // Hunks and bytes come from the commit, never the work tree.
        let file = try await rig.service.file(session.id, path: "A.txt", target: .commit(commit))
        #expect(file.hunks.flatMap(\.lines).map(\.text) == ["v1"])
        let current = try await rig.service.blob(session.id, path: "A.txt", side: .current, sizeOnly: false, target: .commit(commit))
        #expect(current.data == Data("v1\n".utf8))
        #expect(await code {
            try await rig.service.blob(session.id, path: "A.txt", side: .base, sizeOnly: false, target: .commit(commit))
        } == .notFound)
    }

    @Test func aCommitOutsideTheSessionsListIsNotFound() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let before = try await rig.head() // the repository's first commit, made before the session started
        let session = try await rig.f.rootSession()
        try await GitFixture.commitFile("Mine.txt", in: rig.f.repo)
        #expect(await code { try await rig.service.commit(session.id, sha: before) } == .notFound)
        #expect(await code { try await rig.service.commit(session.id, sha: String(repeating: "e", count: 40)) } == .notFound)
        #expect(await code {
            try await rig.service.file(session.id, path: "README.md", target: .commit(before))
        } == .notFound)
    }

    @Test func aDeletedFileInACommitHasABaseButNoCurrent() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        try FileManager.default.removeItem(at: rig.f.repo.appending(path: "README.md"))
        try await GitFixture.commitAll("drop readme", in: rig.f.repo)
        let commit = try await rig.head()
        #expect(try await rig.service.blob(session.id, path: "README.md", side: .base, sizeOnly: false, target: .commit(commit)).data
            == Data("hello\n".utf8))
        #expect(await code {
            try await rig.service.blob(session.id, path: "README.md", side: .current, sizeOnly: false, target: .commit(commit))
        } == .notFound)
    }

    /// A commit never changes: its cards' reads reuse the diff `diff.commit` computed; `diff.commit` itself always checks
    /// the session's list again.
    @Test func aCommitsReadsReuseItsDiffWhileTheCommitItselfIsCheckedAgain() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let session = try await rig.f.rootSession()
        let start = try #require(session.startHead)
        try await GitFixture.commitFile("A.txt", in: rig.f.repo)
        let commit = try await rig.head()
        _ = try await rig.service.commit(session.id, sha: commit)

        // The checkout moves back past it: the session no longer lists it.
        try await GitFixture.git(["reset", "--hard", start], in: rig.f.repo)
        #expect(try await rig.service.file(session.id, path: "A.txt", target: .commit(commit)).hunks.isEmpty == false)
        #expect(await code { try await rig.service.commit(session.id, sha: commit) } == .notFound)
        // Refused once, it is no longer cached either.
        #expect(await code { try await rig.service.file(session.id, path: "A.txt", target: .commit(commit)) } == .notFound)
    }
}
