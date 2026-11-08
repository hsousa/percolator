import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SessionPreviewTests {
    private func preview(
        _ f: ManagerFixture, _ project: Project, _ name: String, _ workspace: WorkspaceRequest? = nil
    ) async throws -> WorkspacePreview {
        try await f.manager.previewWorkspace(SessionPreviewParams(projectID: project.id, name: name, workspace: workspace))
    }

    private func writeLocalConfig(_ json: String, in f: ManagerFixture) throws {
        try json.write(to: f.repo.appending(path: ".percolator.local.json"), atomically: true, encoding: .utf8)
    }

    /// The branch and directory name a created session actually got.
    private func created(_ session: Session) throws -> (branch: String, directoryName: String) {
        guard case let .worktree(path, branch?, _, _) = session.workspace else {
            Issue.record("expected an owned worktree workspace")
            throw CancellationError()
        }
        return (branch, URL(fileURLWithPath: path).lastPathComponent)
    }

    @Test func defaultsToANewWorktreeForAGitProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(try await preview(f, project, "Fix Sync") == WorkspacePreview(kind: .worktree, branch: "fix-sync", directoryName: "fix-sync"))
    }

    @Test func defaultWorkspaceRootConfigPreviewsRoot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeLocalConfig(#"{"sessions": {"defaultWorkspace": "root"}}"#, in: f)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(try await preview(f, project, "x") == WorkspacePreview(kind: .root))
    }

    @Test func nonGitProjectPreviewsRoot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: folder.path)
        #expect(try await preview(f, project, "x") == WorkspacePreview(kind: .root))
    }

    @Test func branchPrefixIsAppliedToTheBranchOnly() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeLocalConfig(#"{"worktrees": {"branchPrefix": "hugo/"}}"#, in: f)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(try await preview(f, project, "Fix Sync") == WorkspacePreview(kind: .worktree, branch: "hugo/fix-sync", directoryName: "fix-sync"))
    }

    @Test func anExistingBranchGetsASuffixAndCreateMatchesThePreview() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await Git().run(["branch", "fix-sync"], in: f.repo)
        let previewed = try await preview(f, project, "Fix Sync")
        #expect(previewed == WorkspacePreview(kind: .worktree, branch: "fix-sync-2", directoryName: "fix-sync-2"))

        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "Fix Sync", workspace: nil)).session
        let made = try created(session)
        #expect(made.branch == previewed.branch)
        #expect(made.directoryName == previewed.directoryName)
    }

    @Test func anExistingDirectoryGetsASuffixAndCreateMatchesThePreview() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try FileManager.default.createDirectory(
            at: f.paths.worktreesRoot.appending(path: "snout/fix-sync", directoryHint: .isDirectory), withIntermediateDirectories: true
        )
        let previewed = try await preview(f, project, "Fix Sync")
        #expect(previewed == WorkspacePreview(kind: .worktree, branch: "fix-sync-2", directoryName: "fix-sync-2"))

        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "Fix Sync", workspace: nil)).session
        let made = try created(session)
        #expect(made.branch == previewed.branch)
        #expect(made.directoryName == previewed.directoryName)
    }

    @Test func aFollowingSessionWithTheSameNameIsPreviewedWithTheNextSuffix() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "dup", workspace: nil)).session
        #expect(try await preview(f, project, "dup") == WorkspacePreview(kind: .worktree, branch: "dup-2", directoryName: "dup-2"))
    }

    @Test func anExplicitBranchIsEchoedAndTheDirectoryFollowsTheName() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let request = WorkspaceRequest.newWorktree(branch: "feature/mine", baseRef: nil)
        let previewed = try await preview(f, project, "Fix Sync", request)
        #expect(previewed == WorkspacePreview(kind: .worktree, branch: "feature/mine", directoryName: "fix-sync"))

        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "Fix Sync", workspace: request)).session
        let made = try created(session)
        #expect(made.branch == previewed.branch)
        #expect(made.directoryName == previewed.directoryName)
    }

    @Test func aRootRequestPreviewsRootEvenWhenTheDefaultIsAWorktree() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(try await preview(f, project, "x", .root) == WorkspacePreview(kind: .root))
    }

    @Test func anExistingWorktreePreviewsItsBranch() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(SessionCreateParams(projectID: project.id, name: "other", workspace: nil)).session
        guard case let .worktree(path, branch, _, _) = session.workspace else {
            Issue.record("expected a worktree")
            return
        }
        let previewed = try await preview(f, project, "again", .existingWorktree(path: path))
        #expect(previewed.kind == .worktree)
        #expect(previewed.branch == branch)
        #expect(previewed.directoryName == "other")

        await #expect(throws: ProtocolError.self) { try await preview(f, project, "again", .existingWorktree(path: "/definitely/not/a/worktree")) }
    }

    @Test func anEmptyNamePreviewsLikeTheEmptySlugPlaceholder() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let expected = WorkspacePreview(kind: .worktree, branch: Slug.make(""), directoryName: Slug.make(""))
        #expect(try await preview(f, project, "") == expected)
        #expect(try await preview(f, project, "  \n ") == expected)
    }

    @Test func anUnknownProjectIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let missing = ProjectID(host: ManagerFixture.host, local: "nope")
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.previewWorkspace(SessionPreviewParams(projectID: missing, name: "x", workspace: nil))
        }
        #expect(error?.code == .notFound)
    }

    @Test func aNewWorktreeOnANonGitProjectIsInvalid() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: folder.path)
        let error = await #expect(throws: ProtocolError.self) { try await preview(f, project, "x", .newWorktree(branch: nil, baseRef: nil)) }
        #expect(error?.code == .invalidRequest)
    }

    @Test func anExplicitBranchWhoseDirectoryExistsIsInvalidLikeCreate() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try FileManager.default.createDirectory(
            at: f.paths.worktreesRoot.appending(path: "snout/fix-sync", directoryHint: .isDirectory), withIntermediateDirectories: true
        )
        let request = WorkspaceRequest.newWorktree(branch: "feature/mine", baseRef: nil)
        let error = await #expect(throws: ProtocolError.self) { try await preview(f, project, "Fix Sync", request) }
        #expect(error?.code == .invalidRequest)
        #expect(error?.message.contains("Worktree path already exists") == true)
    }

    @Test func anInvalidExplicitBranchNameIsInvalidLikeCreate() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let error = await #expect(throws: ProtocolError.self) {
            try await preview(f, project, "x", .newWorktree(branch: "bad..name", baseRef: nil))
        }
        #expect(error?.code == .invalidBranchName)
    }

    @Test func previewCreatesNothingAndChangesNoState() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let before = await f.store.welcomeState()
        let worktreesBefore = try await Git().run(["worktree", "list", "--porcelain"], in: f.repo)
        let branchesBefore = try await Git().run(["branch", "--list"], in: f.repo)

        _ = try await preview(f, project, "Fix Sync")
        _ = try await preview(f, project, "Fix Sync", .newWorktree(branch: "b", baseRef: nil))

        let after = await f.store.welcomeState()
        #expect(after.seq == before.seq)
        #expect(after.snapshot == before.snapshot)
        #expect(try await Git().run(["worktree", "list", "--porcelain"], in: f.repo) == worktreesBefore)
        #expect(try await Git().run(["branch", "--list"], in: f.repo) == branchesBefore)
        #expect(!FileManager.default.fileExists(atPath: f.paths.worktreesRoot.appending(path: "snout/fix-sync").path))
    }
}
