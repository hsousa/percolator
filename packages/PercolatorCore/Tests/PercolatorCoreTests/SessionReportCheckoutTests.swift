import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #1120: `session.report` of `done` is checked against the session's checkout: uncommitted changes or commits that
/// landed nowhere refuse it `reportUnconfirmed` (nothing stored) until it is sent again with `confirm`. `handoff`,
/// `blocked` and `failed` are never checked; a folder git can't read is never a reason to refuse.
@Suite(.timeLimit(.minutes(1))) struct SessionReportCheckoutTests {
    private func report(
        _ f: ManagerFixture, _ session: Session, _ state: SessionOutcomeState = .done, confirm: Bool? = nil
    ) async throws -> Session {
        try await f.manager.reportSession(SessionReportParams(sessionID: session.id, state: state, summary: "finished", confirm: confirm))
    }

    /// The refusal's message, or nil when the report was stored.
    private func refusal(_ f: ManagerFixture, _ session: Session, confirm: Bool? = nil) async throws -> String? {
        do {
            _ = try await report(f, session, confirm: confirm)
            return nil
        } catch let error as ProtocolError where error.code == .reportUnconfirmed {
            return error.message
        }
    }

    private func worktreeSession(_ f: ManagerFixture) async throws -> (Session, URL) {
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "wt", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        guard case let .worktree(path, _, _, _) = session.workspace else { throw CheckoutTestError.notAWorktree }
        return (session, URL(fileURLWithPath: path, isDirectory: true))
    }

    private func branch(of session: Session) -> String? {
        guard case let .worktree(_, branch, _, _) = session.workspace else { return nil }
        return branch
    }

    private enum CheckoutTestError: Error { case notAWorktree }

    // MARK: Worktree

    @Test func aCleanWorktreeWithNothingCommittedIsStoredAtOnce() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, _) = try await worktreeSession(f)
        let stored = try await report(f, session)
        #expect(stored.outcome?.state == .done)
    }

    @Test func uncommittedChangesRefuseDoneAndStoreNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree) = try await worktreeSession(f)
        try GitFixture.write("edited\n", to: "README.md", in: worktree)
        try GitFixture.write("new\n", to: "notes.txt", in: worktree)

        let message = try #require(try await refusal(f, session))
        #expect(message.contains("2 files uncommitted"))
        #expect(message.contains("handoff"))
        #expect(message.contains("confirm"))
        #expect(await f.store.session(session.id)?.outcome == nil)
    }

    @Test func aRefusedDoneKeepsTheEarlierOutcome() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree) = try await worktreeSession(f)
        _ = try await report(f, session, .blocked)
        try GitFixture.write("edited\n", to: "README.md", in: worktree)
        #expect(try await refusal(f, session) != nil)
        #expect(await f.store.session(session.id)?.outcome?.state == .blocked)
    }

    @Test func confirmStoresDoneDespiteUncommittedChanges() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree) = try await worktreeSession(f)
        try GitFixture.write("edited\n", to: "README.md", in: worktree)
        let stored = try await report(f, session, confirm: true)
        #expect(stored.outcome?.state == .done)
        #expect(await f.store.session(session.id)?.outcome?.state == .done)
    }

    @Test func commitsOnNeitherTheBaseNorARemoteRefuseDone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree) = try await worktreeSession(f)
        try await GitFixture.commitFile("a.txt", in: worktree)
        try await GitFixture.commitFile("b.txt", in: worktree)

        let message = try #require(try await refusal(f, session))
        #expect(message.contains("2 commits"))
        #expect(!message.contains("uncommitted"))
    }

    @Test func oneUncommittedFileAndOneCommitAreCountedInTheSingular() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree) = try await worktreeSession(f)
        try await GitFixture.commitFile("a.txt", in: worktree)
        try GitFixture.write("edited\n", to: "README.md", in: worktree)

        let message = try #require(try await refusal(f, session))
        #expect(message.contains("1 file uncommitted"))
        #expect(message.contains("1 commit "))
    }

    @Test func commitsMergedIntoTheBaseAreStoredAtOnce() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree) = try await worktreeSession(f)
        try await GitFixture.commitFile("a.txt", in: worktree)
        let branch = try #require(branch(of: session))
        try await GitFixture.git(["merge", "--ff-only", branch], in: f.repo)

        #expect(try await refusal(f, session) == nil)
        #expect(await f.store.session(session.id)?.outcome?.state == .done)
    }

    /// A worktree whose stored base is a commit (a fork's): commits the main checkout's branch took in count as landed, as
    /// archive's merge check sees them.
    @Test func commitsTheMainCheckoutTookInAreLandedWhateverTheStoredBase() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let base = try await GitFixture.git(["rev-parse", "HEAD"], in: f.repo).trimmingCharacters(in: .whitespacesAndNewlines)
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "fork", workspace: .newWorktree(branch: nil, baseRef: base))
        ).session
        guard case let .worktree(path, branch?, _, _) = session.workspace else { throw CheckoutTestError.notAWorktree }
        try await GitFixture.commitFile("a.txt", in: URL(fileURLWithPath: path, isDirectory: true))
        try await GitFixture.git(["merge", "--ff-only", branch], in: f.repo)

        #expect(try await refusal(f, session) == nil)
    }

    @Test func everyUntrackedFileInANewFolderCounts() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree) = try await worktreeSession(f)
        for name in ["one", "two", "three"] { try GitFixture.write("x\n", to: "Feature/\(name).swift", in: worktree) }
        let message = try #require(try await refusal(f, session))
        #expect(message.contains("3 files uncommitted"), "\(message)")
    }

    @Test func commitsPushedToARemoteAreStoredAtOnce() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try await GitFixture.addOrigin(to: f.repo)
        let (session, worktree) = try await worktreeSession(f)
        try await GitFixture.commitFile("a.txt", in: worktree)
        // The worktree flow lands `<sha>:main` on the remote and never moves the main checkout.
        try await GitFixture.git(["push", "origin", "HEAD:main"], in: worktree)

        #expect(try await refusal(f, session) == nil)
    }

    @Test func aWorktreeFolderThatIsGoneIsNotChecked() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree) = try await worktreeSession(f)
        try FileManager.default.removeItem(at: worktree)
        #expect(try await refusal(f, session) == nil)
    }

    // MARK: Other outcomes

    @Test(arguments: [SessionOutcomeState.handoff, .blocked, .failed])
    func otherOutcomesAreNeverChecked(state: SessionOutcomeState) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (session, worktree) = try await worktreeSession(f)
        try GitFixture.write("edited\n", to: "README.md", in: worktree)
        try await GitFixture.commitFile("a.txt", in: worktree)
        let stored = try await report(f, session, state)
        #expect(stored.outcome?.state == state)
    }

    // MARK: Project root

    @Test func aRootSessionWithUncommittedChangesIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try GitFixture.write("edited\n", to: "README.md", in: f.repo)
        let message = try #require(try await refusal(f, session))
        #expect(message.contains("1 file uncommitted"))
    }

    @Test func aRootSessionsUnpushedCommitsAreRefusedAndStoredOncePushed() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try await GitFixture.addOrigin(to: f.repo)
        let session = try await f.rootSession()
        try await GitFixture.commitFile("a.txt", in: f.repo)

        let message = try #require(try await refusal(f, session))
        #expect(message.contains("1 commit "))
        try await GitFixture.git(["push", "origin", "main"], in: f.repo)
        #expect(try await refusal(f, session) == nil)
    }

    @Test func aRootSessionWithoutAnyRemoteChecksOnlyUncommittedChanges() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await GitFixture.commitFile("a.txt", in: f.repo)
        #expect(try await refusal(f, session) == nil)
    }

    @Test func aFolderOutsideGitIsStoredAtOnce() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "x\n".write(to: folder.appending(path: "file.txt"), atomically: true, encoding: .utf8)
        let project = try await f.manager.addProject(path: folder.path)
        let session = try await f.rootSession(in: project.id)
        #expect(try await refusal(f, session) == nil)
        #expect(await f.store.session(session.id)?.outcome?.state == .done)
    }
}
