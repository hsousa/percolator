import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ProjectRemoveWorktreeTests {
    private func worktreeSession(_ f: ManagerFixture, _ project: Project, _ name: String) async throws -> (Session, String) {
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: name, workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        guard case let .worktree(path, _, _, _) = session.workspace else { throw CocoaError(.fileNoSuchFile) }
        return (session, path)
    }

    private func branches(_ f: ManagerFixture, _ name: String) async throws -> String {
        try await Git().run(["branch", "--list", name], in: f.repo)
    }

    private func commit(in path: String) async throws {
        let worktree = URL(fileURLWithPath: path, isDirectory: true)
        try "work\n".write(toFile: path + "/work.txt", atomically: true, encoding: .utf8)
        try await Git().run(["add", "."], in: worktree)
        try await Git().run([
            "-c", "user.name=Percolator", "-c", "user.email=percolator@example.com",
            "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "commit", "-m", "work",
        ], in: worktree)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCleanOwnedWorktreeIsRemovedWithItsBranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let (_, path) = try await worktreeSession(f, project, "temp")
        let removal = try await f.manager.removeProject(project.id, removeWorktrees: true, force: false)
        #expect(removal.keptWorktrees.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: path))
        await f.manager.waitForWorktreeCleanups(project.id)
        #expect(try await branches(f, "temp").isEmpty)
        #expect(try await Git().run(["worktree", "list", "--porcelain"], in: f.repo).contains("temp") == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func aDirtyWorktreeIsKeptAndReported() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let (_, path) = try await worktreeSession(f, project, "dirty")
        try "wip\n".write(toFile: path + "/wip.txt", atomically: true, encoding: .utf8)
        let removal = try await f.manager.removeProject(project.id, removeWorktrees: true, force: false)
        #expect(removal.keptWorktrees == [KeptWorktree(path: path, reason: .dirty)])
        #expect(FileManager.default.fileExists(atPath: path + "/wip.txt"))
        #expect(try await branches(f, "dirty").contains("dirty"))
        #expect(await f.store.project(project.id) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnmergedBranchKeepsItsWorktree() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let (_, path) = try await worktreeSession(f, project, "unmerged")
        try await commit(in: path)
        let removal = try await f.manager.removeProject(project.id, removeWorktrees: true, force: false)
        #expect(removal.keptWorktrees == [KeptWorktree(path: path, reason: .unmerged)])
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(try await branches(f, "unmerged").contains("unmerged"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aWorktreeNotOwnedIsNeverTouched() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let manual = f.temp.url.appending(path: "manual-wt", directoryHint: .isDirectory)
        _ = try await Git().run(["worktree", "add", "-b", "manual", manual.path], in: f.repo)
        let adopted = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "adopted", workspace: .existingWorktree(path: manual.path))
        ).session
        guard case .worktree(_, _, _, false) = adopted.workspace else { Issue.record("expected an adopted worktree"); return }
        let removal = try await f.manager.removeProject(project.id, removeWorktrees: true, force: false)
        #expect(removal.keptWorktrees.isEmpty)
        #expect(FileManager.default.fileExists(atPath: manual.path))
        #expect(try await branches(f, "manual").contains("manual"))
    }

    @Test(.timeLimit(.minutes(1)))
    func anArchivedSessionsWorktreeStillOnDiskIsHandled() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let (session, path) = try await worktreeSession(f, project, "kept-on-archive")
        _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: false))
        #expect(FileManager.default.fileExists(atPath: path))
        let removal = try await f.manager.removeProject(project.id, removeWorktrees: true, force: false)
        #expect(removal.keptWorktrees.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test(.timeLimit(.minutes(1)))
    func twoSessionsOnOneWorktreeAreHandledOnce() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let (_, path) = try await worktreeSession(f, project, "shared")
        try "wip\n".write(toFile: path + "/wip.txt", atomically: true, encoding: .utf8)
        _ = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "adopter", workspace: .existingWorktree(path: path)))
        let removal = try await f.manager.removeProject(project.id, removeWorktrees: true, force: false)
        #expect(removal.keptWorktrees == [KeptWorktree(path: path, reason: .dirty)])
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutRemoveWorktreesEveryWorktreeStays() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let (_, clean) = try await worktreeSession(f, project, "clean")
        let (_, dirty) = try await worktreeSession(f, project, "dirty")
        try "wip\n".write(toFile: dirty + "/wip.txt", atomically: true, encoding: .utf8)
        let removal = try await f.manager.removeProject(project.id, removeWorktrees: false, force: false)
        #expect(removal.keptWorktrees.isEmpty)
        #expect(FileManager.default.fileExists(atPath: clean))
        #expect(FileManager.default.fileExists(atPath: dirty))
        #expect(try await branches(f, "clean").contains("clean"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aWorktreeDeletedOutsidePercolatorIsSkipped() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let (session, path) = try await worktreeSession(f, project, "gone")
        guard case let .worktree(_, branch?, _, _) = session.workspace else { Issue.record("expected a branch"); return }
        try await Git().run(["worktree", "remove", "--force", path], in: f.repo)
        let removal = try await f.manager.removeProject(project.id, removeWorktrees: true, force: false)
        #expect(removal.keptWorktrees.isEmpty)
        // Its folder was gone, so nothing ran for it: the branch stays.
        #expect(try await branches(f, branch).contains(branch))
    }

    @Test(.timeLimit(.minutes(1)))
    func aGitFailureKeepsTheWorktreeAsDirty() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let (_, path) = try await worktreeSession(f, project, "locked")
        // A locked worktree refuses a plain `git worktree remove`.
        try await Git().run(["worktree", "lock", path], in: f.repo)
        let removal = try await f.manager.removeProject(project.id, removeWorktrees: true, force: false)
        #expect(removal.keptWorktrees == [KeptWorktree(path: path, reason: .dirty)])
        #expect(FileManager.default.fileExists(atPath: path))
    }

    @Test(.timeLimit(.minutes(1)))
    func aWorktreeOnABranchThatIsntOursIsRemovedWhateverItsCommitsAndTheBranchStays() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try await Git().run(["branch", "feature"], in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "theirs", workspace: .existingBranch(name: "feature"))
        ).session
        guard case let .worktree(path, _, nil, true) = session.workspace else { Issue.record("expected an owned worktree without baseRef"); return }
        try await commit(in: path)
        let removal = try await f.manager.removeProject(project.id, removeWorktrees: true, force: false)
        #expect(removal.keptWorktrees.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(try await branches(f, "feature").contains("feature"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aBranchDeletedOutsidePercolatorStillGetsTheDirtyCheckAndTheRemoval() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let (dirtySession, dirty) = try await worktreeSession(f, project, "dirty-orphan")
        let (cleanSession, clean) = try await worktreeSession(f, project, "clean-orphan")
        for session in [dirtySession, cleanSession] {
            guard case let .worktree(path, branch?, _, _) = session.workspace else { Issue.record("expected a branch"); return }
            // A checked-out branch can't be deleted: detach first.
            try await Git().run(["checkout", "--detach"], in: URL(fileURLWithPath: path, isDirectory: true))
            try await Git().run(["branch", "-D", branch], in: f.repo)
        }
        try "wip\n".write(toFile: dirty + "/wip.txt", atomically: true, encoding: .utf8)
        let removal = try await f.manager.removeProject(project.id, removeWorktrees: true, force: false)
        #expect(removal.keptWorktrees == [KeptWorktree(path: dirty, reason: .dirty)])
        #expect(FileManager.default.fileExists(atPath: dirty + "/wip.txt"))
        #expect(!FileManager.default.fileExists(atPath: clean))
    }

    @Test(.timeLimit(.minutes(1)))
    func aCommitFailureAfterTheWorktreesWentLeavesTheProjectAndARetryReportsTheKeptOnes() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let (_, clean) = try await worktreeSession(f, project, "clean-first")
        let (_, dirty) = try await worktreeSession(f, project, "dirty-first")
        try "wip\n".write(toFile: dirty + "/wip.txt", atomically: true, encoding: .utf8)
        let obstruction = f.paths.root.appending(path: "removed-projects")
        try Data("x".utf8).write(to: obstruction)

        do {
            _ = try await f.manager.removeProject(project.id, removeWorktrees: true, force: false)
            Issue.record("expected the commit to fail")
        } catch let error as ProtocolError {
            #expect(error.code == .internalError)
        }
        #expect(await f.store.project(project.id) != nil)
        #expect(!FileManager.default.fileExists(atPath: clean))
        #expect(FileManager.default.fileExists(atPath: dirty + "/wip.txt"))

        try FileManager.default.removeItem(at: obstruction)
        let removal = try await f.manager.removeProject(project.id, removeWorktrees: true, force: false)
        #expect(removal.keptWorktrees == [KeptWorktree(path: dirty, reason: .dirty)])
        #expect(await f.store.project(project.id) == nil)
    }
}
