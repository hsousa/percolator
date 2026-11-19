import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SessionRenameTests {
    private func worktreeSession(_ f: ManagerFixture, name: String = "temp", branch: String? = nil) async throws -> (Project, Session) {
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: name, workspace: .newWorktree(branch: branch, baseRef: nil))
        ).session
        return (project, session)
    }

    private func branchOf(_ session: Session) -> String? {
        guard case let .worktree(_, branch, _, _) = session.workspace else { return nil }
        return branch
    }

    private func pathOf(_ session: Session) -> String? {
        guard case let .worktree(path, _, _, _) = session.workspace else { return nil }
        return path
    }

    private func exists(_ f: ManagerFixture, _ branch: String) async throws -> Bool {
        try await WorktreeService().branchExists(repository: f.repo, branch: branch)
    }

    private func markPending(_ f: ManagerFixture, _ id: SessionID) async throws {
        _ = try await f.store.updateSession(id) { $0.namePending = true }
    }

    private func expectCode(_ code: ProtocolError.Code, _ body: () async throws -> Session) async {
        do {
            let session = try await body()
            Issue.record("expected \(code), got \(session.name)")
        } catch let error as ProtocolError {
            #expect(error.code == code, "\(error.message)")
        } catch {
            Issue.record("expected a ProtocolError, got \(error)")
        }
    }

    // MARK: Name

    @Test func renameNameOnlyPublishesOneUpsertAndClearsNamePending() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await markPending(f, session.id)
        var events = f.hub.subscribe().makeAsyncIterator()

        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "  Fix the sync  "))
        #expect(renamed.name == "Fix the sync")
        #expect(renamed.namePending == nil)
        #expect(renamed.workspace == .root)
        #expect(await f.store.session(session.id) == renamed)

        let event = try #require(await events.next())
        guard case let .sessionUpserted(published) = event.event else { Issue.record("expected session.upserted"); return }
        #expect(published == renamed)
        // Only one: the next thing published is ours, not a second upsert of the rename.
        _ = try await f.store.updateSession(session.id) { $0.unread = true }
        guard case let .sessionUpserted(next) = try #require(await events.next()).event else { Issue.record("expected session.upserted"); return }
        #expect(next.unread == true)
    }

    @Test func anUnchangedNameStillClearsNamePendingAndChangesNothingElse() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession(named: "same")
        try await markPending(f, session.id)
        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "same"))
        #expect(renamed.name == "same")
        #expect(renamed.namePending == nil)
        // Without anything pending, the same name is a no-op that still answers the session.
        let again = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "same"))
        #expect(again == renamed)
    }

    @Test func theNamerLeavesNamePendingForItsCallerToClear() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try await markPending(f, session.id)
        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Generated"), origin: .namer)
        #expect(renamed.name == "Generated")
        #expect(renamed.namePending == true)
    }

    @Test func emptyAndWhitespaceNamesAreRefusedButLongOnesAreNot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession(named: "keep")
        for name in ["", "   ", "\n\t"] {
            await expectCode(.invalidRequest) { try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: name)) }
        }
        // No length cap, as for createSession: the namer is never refused over length.
        let long = String(repeating: "y", count: 1_000)
        #expect(try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: long)).name == long)
    }

    @Test func neitherNameNorBranchIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        await expectCode(.invalidRequest) { try await f.manager.renameSession(SessionRenameParams(sessionID: session.id)) }
    }

    @Test func unknownArchivedAndMissingSessionsAreRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        await expectCode(.notFound) {
            try await f.manager.renameSession(SessionRenameParams(sessionID: SessionID(host: ManagerFixture.host, local: "nope"), name: "x"))
        }
        let archived = try await f.rootSession(named: "old")
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: archived.id, removeWorktree: false, force: false))
        await expectCode(.invalidRequest) { try await f.manager.renameSession(SessionRenameParams(sessionID: archived.id, name: "x")) }
        #expect(await f.store.session(archived.id)?.name == "old")

        let missing = try await f.rootSession(named: "gone")
        _ = try await f.store.updateSession(missing.id) { $0.status = .missing }
        await expectCode(.invalidRequest) { try await f.manager.renameSession(SessionRenameParams(sessionID: missing.id, name: "x")) }
    }

    @Test func anotherOperationOnTheSessionMakesRenameBusy() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession(named: "held")
        try await f.manager.beginOperation(on: session.id)
        await expectCode(.sessionBusy) { try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "x")) }
        await f.manager.endOperation(on: session.id)
        #expect(try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "x")).name == "x")
    }

    @Test func aRenameSurvivesARestart() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        try await markPending(f, session.id)
        _ = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Kept", branch: "kept"))

        await f.store.flush()
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        let stored = try #require(await reloaded.session(session.id))
        #expect(stored.name == "Kept")
        #expect(branchOf(stored) == "kept")
        #expect(stored.namePending == nil)
    }

    // MARK: Branch

    @Test func aBranchRenameRenamesTheGitBranchAndKeepsTheWorktreePath() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        let path = try #require(pathOf(session))

        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: "feature/sync"))
        #expect(branchOf(renamed) == "feature/sync")
        #expect(pathOf(renamed) == path)
        #expect(renamed.name == "temp")
        #expect(try await exists(f, "feature/sync"))
        #expect(try await exists(f, "temp") == false)
        #expect(try await WorktreeService().currentBranch(worktree: URL(fileURLWithPath: path)) == "feature/sync")
        guard case let .worktree(_, _, baseRef, owned) = renamed.workspace else { Issue.record("expected worktree"); return }
        #expect(baseRef == "HEAD")
        #expect(owned)
    }

    @Test func nameAndBranchTogetherAreOneUpdate() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        var events = f.hub.subscribe().makeAsyncIterator()
        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Both", branch: "both"))
        #expect(renamed.name == "Both")
        #expect(branchOf(renamed) == "both")
        guard case let .sessionUpserted(published) = try #require(await events.next()).event else { Issue.record("expected session.upserted"); return }
        #expect(published == renamed)
    }

    @Test func theSameBranchIsANoOpForGit() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        // Typed, it exists (it is ours): no `branchExists`.
        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: "temp"))
        #expect(branchOf(renamed) == "temp")
        #expect(try await exists(f, "temp"))
    }

    @Test func aTypedBranchThatExistsIsRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        try await GitFixture.git(["branch", "taken"], in: f.repo)
        await expectCode(.branchExists) {
            try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Not applied", branch: "taken"))
        }
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.name == "temp")
        #expect(branchOf(stored) == "temp")
        #expect(try await exists(f, "temp"))
    }

    @Test func aBranchCheckedOutElsewhereIsTaken() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (project, session) = try await worktreeSession(f, name: "one")
        _ = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "two", workspace: .newWorktree(branch: nil, baseRef: nil))).session
        // `two` is checked out in the other session's worktree, `main` in the project folder.
        for branch in ["two", "main"] {
            await expectCode(.branchExists) { try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: branch)) }
        }
        #expect(branchOf(try #require(await f.store.session(session.id))) == "one")
    }

    @Test func invalidBranchNamesAreRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        for branch in ["a..b", "", "-f", "has space", "@", "x.lock", "@{-1}"] {
            await expectCode(.invalidBranchName) { try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: branch)) }
        }
        #expect(try await exists(f, "temp"))
    }

    @Test func aRootSessionCantRenameABranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession(named: "root")
        await expectCode(.invalidRequest) { try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "x", branch: "new")) }
        #expect(await f.store.session(session.id)?.name == "root")
        #expect(try await exists(f, "new") == false)
    }

    @Test func aDetachedWorktreeSessionCantRenameABranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let detached = f.temp.url.appending(path: "detached", directoryHint: .isDirectory)
        try await GitFixture.git(["worktree", "add", "--detach", detached.path], in: f.repo)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "d", workspace: .existingWorktree(path: detached.path))).session
        #expect(branchOf(session) == nil)
        await expectCode(.invalidRequest) { try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: "new")) }
    }

    @Test func whenHeadMovedTheBranchIsLeftAndTheWorkspaceFollowsHead() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        let path = try #require(pathOf(session))
        try await GitFixture.git(["switch", "-c", "other"], in: URL(fileURLWithPath: path))

        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Named", branch: "wanted"))
        #expect(renamed.name == "Named")
        #expect(branchOf(renamed) == "other")
        #expect(try await exists(f, "wanted") == false)
        #expect(try await exists(f, "temp") == false, "merged and abandoned: deleted (#817)")
        #expect(try await exists(f, "other"))
    }

    @Test func whenHeadIsDetachedTheWorkspaceLosesItsBranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        let path = try #require(pathOf(session))
        try await GitFixture.git(["switch", "--detach"], in: URL(fileURLWithPath: path))

        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: "wanted"))
        #expect(branchOf(renamed) == nil)
        #expect(try await exists(f, "wanted") == false)
        #expect(try await exists(f, "temp") == false)
    }

    private func baseRefOf(_ session: Session) -> String? {
        guard case let .worktree(_, _, baseRef, _) = session.workspace else { return nil }
        return baseRef
    }

    /// A worktree session whose worktree the person switched to `feature-x` (with an unmerged commit), renamed so the
    /// workspace follows HEAD.
    private func sessionFollowingFeatureBranch(_ f: ManagerFixture) async throws -> Session {
        let (_, session) = try await worktreeSession(f)
        let worktree = URL(fileURLWithPath: try #require(pathOf(session)))
        try await GitFixture.git(["switch", "-c", "feature-x"], in: worktree)
        try GitFixture.write("work\n", to: "work.txt", in: worktree)
        try await GitFixture.commitAll("work", in: worktree)
        return try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: "wanted"))
    }

    @Test func aBranchFollowedFromHeadIsNotOursAndThatSurvivesARestart() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let renamed = try await sessionFollowingFeatureBranch(f)
        #expect(branchOf(renamed) == "feature-x")
        #expect(baseRefOf(renamed) == nil)
        guard case let .worktree(_, _, _, owned) = renamed.workspace else { Issue.record("expected worktree"); return }
        #expect(owned)

        await f.store.flush()
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        _ = try await reloaded.load()
        let stored = try #require(await reloaded.session(renamed.id))
        #expect(stored.workspace == renamed.workspace)
    }

    @Test(arguments: [false, true])
    func archiveAfterHeadMovedKeepsTheFollowedBranch(force: Bool) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let renamed = try await sessionFollowingFeatureBranch(f)
        let path = try #require(pathOf(renamed))
        // Unmerged, but the person's: no `branchUnmerged` refusal, never deleted, not even by force.
        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: renamed.id, removeWorktree: true, force: force))
        #expect(archived.status == .archived)
        #expect(FileManager.default.fileExists(atPath: path) == false)
        #expect(try await exists(f, "feature-x"))
    }

    @Test func archiveAfterDetachedHeadStillRemovesTheWorktree() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        let path = try #require(pathOf(session))
        try await GitFixture.git(["switch", "--detach"], in: URL(fileURLWithPath: path))
        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: "wanted"))
        #expect(branchOf(renamed) == nil)
        #expect(baseRefOf(renamed) == nil)

        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false))
        #expect(archived.status == .archived)
        #expect(FileManager.default.fileExists(atPath: path) == false)
        #expect(try await exists(f, "temp") == false)
    }

    @Test func theNamerPrefixesAndSuffixesATakenBranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try #"{"worktrees": {"branchPrefix": "hugo/"}}"#.write(to: f.repo.appending(path: ".percolator.local.json"), atomically: true, encoding: .utf8)
        let (project, session) = try await worktreeSession(f)
        #expect(branchOf(session) == "hugo/temp")
        try await GitFixture.git(["branch", "hugo/fix-sync"], in: f.repo)

        let first = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: "fix-sync"), origin: .namer)
        #expect(branchOf(first) == "hugo/fix-sync-2")
        #expect(try await exists(f, "hugo/temp") == false)

        let (_, second) = try await worktreeSession(f, name: "second")
        #expect(second.projectID == project.id)
        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: second.id, branch: "fix-sync"), origin: .namer)
        #expect(branchOf(renamed) == "hugo/fix-sync-3")

        // A generated name equal to the session's own branch keeps it, unsuffixed.
        let same = try await f.manager.renameSession(SessionRenameParams(sessionID: second.id, branch: "fix-sync-3"), origin: .namer)
        #expect(branchOf(same) == "hugo/fix-sync-3")
    }

    @Test func theNamerFollowsAMovedHeadWithoutRenaming() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        try await markPending(f, session.id)
        try await GitFixture.git(["switch", "-c", "other"], in: URL(fileURLWithPath: try #require(pathOf(session))))

        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Generated", branch: "generated"), origin: .namer)
        #expect(renamed.name == "Generated")
        #expect(branchOf(renamed) == "other")
        #expect(renamed.namePending == true)
        #expect(try await exists(f, "generated") == false)
        #expect(try await exists(f, "temp") == false)
    }

    @Test func followingHeadKeepsAnAbandonedBranchWithUnmergedCommits() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        let worktree = URL(fileURLWithPath: try #require(pathOf(session)))
        try GitFixture.write("mine\n", to: "mine.txt", in: worktree)
        try await GitFixture.commitAll("mine", in: worktree)
        try await GitFixture.git(["switch", "-c", "other"], in: worktree)

        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: "wanted"))
        #expect(branchOf(renamed) == "other")
        #expect(try await exists(f, "temp"))
    }

    @Test func followingHeadAfterAnInPlaceBranchRenameDeletesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        try await GitFixture.git(["branch", "-m", "claude/1-x"], in: URL(fileURLWithPath: try #require(pathOf(session))))

        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Named", branch: "wanted"))
        #expect(branchOf(renamed) == "claude/1-x")
        #expect(try await exists(f, "claude/1-x"))
    }

    @Test func theNamerGivesUpWithBranchExistsWhenEverySuffixIsTaken() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        await f.manager.setMaxBranchSuffixForTesting(3)
        for branch in ["busy", "busy-2", "busy-3"] { try await GitFixture.git(["branch", branch], in: f.repo) }
        await expectCode(.branchExists) {
            try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Kept?", branch: "busy"), origin: .namer)
        }
        let stored = try #require(await f.store.session(session.id))
        #expect(stored.name == "temp")
        #expect(branchOf(stored) == "temp")
        #expect(try await exists(f, "busy-4") == false)
    }

    @Test func aTypedBranchTakenBetweenTheCheckAndTheRenameIsBranchExists() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        let repo = f.repo
        // Someone creates the branch right after the check said it was free.
        await f.manager.setBeforeBranchRenameForTesting { target in
            _ = try? await GitFixture.git(["branch", target], in: repo)
        }
        await expectCode(.branchExists) { try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: "raced")) }
        #expect(branchOf(try #require(await f.store.session(session.id))) == "temp")
        #expect(try await exists(f, "temp"))
    }

    @Test func aGeneratedBranchTakenBetweenTheCheckAndTheRenameTakesTheNextSuffix() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        let repo = f.repo
        // Only the first candidate is raced.
        await f.manager.setBeforeBranchRenameForTesting { target in
            if target == "raced" { _ = try? await GitFixture.git(["branch", target], in: repo) }
        }
        let renamed = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: "raced"), origin: .namer)
        #expect(branchOf(renamed) == "raced-2")
        #expect(try await exists(f, "raced-2"))
        #expect(try await exists(f, "temp") == false)
    }

    @Test func aFailedSaveRenamesTheBranchBack() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (project, session) = try await worktreeSession(f)
        // A read-only project directory makes the store's atomic write fail after git renamed the branch.
        let directory = f.paths.projectDirectory(project.id)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }

        await expectCode(.internalError) { try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: "unsaved")) }
        #expect(try await exists(f, "temp"))
        #expect(try await exists(f, "unsaved") == false)
        #expect(branchOf(try #require(await f.store.session(session.id))) == "temp")
    }

    @Test func gitsAlreadyExistsVerdictIsRecognised() {
        let exists = GitError(arguments: ["branch", "-m", "--end-of-options", "a", "b"], status: 128, stderr: "fatal: a branch named 'b' already exists\n")
        #expect(WorktreeService.isBranchAlreadyExists(exists))
        let other = GitError(arguments: ["branch", "-m", "--end-of-options", "a", "b"], status: 128, stderr: "fatal: not a git repository\n")
        #expect(WorktreeService.isBranchAlreadyExists(other) == false)
        let elsewhere = GitError(arguments: ["worktree", "add"], status: 128, stderr: "fatal: a branch named 'b' already exists\n")
        #expect(WorktreeService.isBranchAlreadyExists(elsewhere) == false)
    }

    @Test func archiveAfterABranchRenameDeletesTheRenamedBranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (_, session) = try await worktreeSession(f)
        _ = try await f.manager.renameSession(SessionRenameParams(sessionID: session.id, branch: "renamed"))
        let archived = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false))
        #expect(archived.status == .archived)
        await f.manager.waitForWorktreeCleanups(archived.projectID)
        #expect(try await exists(f, "renamed") == false)
        #expect(try await exists(f, "temp") == false)
    }

    // MARK: project.branches

    @Test func projectBranchesSaysWhereEachLocalBranchIsCheckedOut() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (project, session) = try await worktreeSession(f, name: "wt")
        try await GitFixture.git(["branch", "free"], in: f.repo)
        // Remote-only: listed nowhere.
        try await GitFixture.git(["update-ref", "refs/remotes/origin/remote-only", "HEAD"], in: f.repo)
        // A detached worktree holds no branch.
        let detached = f.temp.url.appending(path: "detached", directoryHint: .isDirectory)
        try await GitFixture.git(["worktree", "add", "--detach", detached.path], in: f.repo)

        let worktree = try #require(pathOf(session))
        let answer = try await f.manager.projectBranches(ProjectBranchesParams(projectID: project.id))
        #expect(answer.defaultBase == "HEAD")
        #expect(answer.branches == [
            BranchInfo(name: "free"),
            BranchInfo(name: "main", checkedOutIn: f.repo.path),
            BranchInfo(name: "wt", checkedOutIn: worktree),
        ])
    }

    @Test func projectBranchesDefaultBaseIsTheConfiguredBaseRef() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try #"{"worktrees": {"baseRef": "main"}}"#.write(to: f.repo.appending(path: ".percolator.local.json"), atomically: true, encoding: .utf8)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(try await f.manager.projectBranches(ProjectBranchesParams(projectID: project.id)).defaultBase == "main")
    }

    @Test func projectBranchesOfANonGitProjectIsEmptyAndOfAnUnknownOneNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let plain = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: plain.path)
        #expect(project.isGitRepository == false)
        #expect(try await f.manager.projectBranches(ProjectBranchesParams(projectID: project.id)) == ProjectBranches(branches: [], defaultBase: "HEAD"))
        await #expect(throws: ProtocolError.self) {
            try await f.manager.projectBranches(ProjectBranchesParams(projectID: ProjectID(host: ManagerFixture.host, local: "nope")))
        }
    }
}
