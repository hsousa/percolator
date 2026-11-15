import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #656: a worktree branch pushed straight to the base's upstream is merged, whatever the main checkout's `HEAD` says;
/// an unmerged branch is refused as `branchUnmerged`, never as uncommitted changes.
@Suite(.timeLimit(.minutes(1))) struct ArchiveMergedUpstreamTests {
    private struct Rig {
        let f: ManagerFixture
        let project: Project
        let session: Session
        let worktree: URL
        let branch: String

        var archive: SessionArchiveParams { SessionArchiveParams(sessionID: session.id, removeWorktree: true, force: false) }
    }

    /// A project with `origin`, and an owned worktree session one commit ahead of `main`.
    private func rig(_ name: String = "feature") async throws -> Rig {
        let f = try await ManagerFixture.make()
        try await GitFixture.addOrigin(to: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: name, workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        guard case let .worktree(path, branch?, _, _) = session.workspace else { throw CocoaError(.fileNoSuchFile) }
        let worktree = URL(fileURLWithPath: path, isDirectory: true)
        try await GitFixture.commitFile("work.txt", in: worktree)
        return Rig(f: f, project: project, session: session, worktree: worktree, branch: branch)
    }

    /// What a worktree flow does when it lands: pushes the branch tip as the remote's `main`, main checkout untouched.
    private func pushAsMain(_ rig: Rig) async throws {
        try await GitFixture.git(["push", "origin", "\(rig.branch):main"], in: rig.worktree)
    }

    private func branchExists(_ rig: Rig) async throws -> Bool {
        try await WorktreeService().branchExists(repository: rig.f.repo, branch: rig.branch)
    }

    @Test func aBranchPushedToTheBasesUpstreamArchivesWithoutForce() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try await pushAsMain(rig)
        let head = try await GitFixture.git(["rev-parse", "HEAD"], in: rig.f.repo)
        let tip = try await GitFixture.git(["rev-parse", rig.branch], in: rig.f.repo)
        #expect(head != tip, "the main checkout never moved")

        let archived = try await rig.f.manager.archiveSession(rig.archive)
        #expect(archived.status == .archived)
        #expect(!FileManager.default.fileExists(atPath: rig.worktree.path))
        await rig.f.manager.waitForWorktreeCleanups(rig.project.id)
        #expect(try await branchExists(rig) == false, "git branch -d refuses it: the cleanup must delete it at the verified tip")
        #expect(try await GitFixture.git(["rev-parse", "HEAD"], in: rig.f.repo) == head)
    }

    @Test func aBranchAheadOfHeadAndUpstreamIsRefusedAsUnmerged() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try await pushAsMain(rig)
        try await GitFixture.commitFile("later.txt", in: rig.worktree)

        await #expect(throws: ProtocolError(code: .branchUnmerged, message: "feature's branch \(rig.branch) has unmerged commits")) {
            try await rig.f.manager.archiveSession(rig.archive)
        }
        #expect(FileManager.default.fileExists(atPath: rig.worktree.path))
        #expect(await rig.f.store.session(rig.session.id)?.status != .archived)
        #expect(try await branchExists(rig))
    }

    @Test func unmergedWinsOverDirtyAndForceArchivesBoth() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try GitFixture.write("wip\n", to: "wip.txt", in: rig.worktree)

        let refused = await #expect(throws: ProtocolError.self) { try await rig.f.manager.archiveSession(rig.archive) }
        #expect(refused?.code == .branchUnmerged)

        var forced = rig.archive
        forced.force = true
        #expect(try await rig.f.manager.archiveSession(forced).status == .archived)
        await rig.f.manager.waitForWorktreeCleanups(rig.project.id)
        #expect(try await branchExists(rig) == false)
    }

    @Test func aPushedBranchWithUncommittedChangesIsRefusedAsDirty() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try await pushAsMain(rig)
        try GitFixture.write("wip\n", to: "wip.txt", in: rig.worktree)

        await #expect(throws: ProtocolError(code: .workspaceDirty, message: "feature has uncommitted changes")) {
            try await rig.f.manager.archiveSession(rig.archive)
        }
    }

    @Test func projectRemovalTakesAPushedWorktreeAndKeepsOneAheadOfUpstream() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try await pushAsMain(rig)
        let ahead = try await rig.f.manager.createSession(
            SessionCreateParams(projectID: rig.project.id, name: "ahead", workspace: .newWorktree(branch: nil, baseRef: nil))
        ).session
        guard case let .worktree(aheadPath, _, _, _) = ahead.workspace else { throw CocoaError(.fileNoSuchFile) }
        try await GitFixture.commitFile("ahead.txt", in: URL(fileURLWithPath: aheadPath, isDirectory: true))

        let removal = try await rig.f.manager.removeProject(rig.project.id, removeWorktrees: true, force: false)
        #expect(removal.keptWorktrees == [KeptWorktree(path: aheadPath, reason: .unmerged)])
        #expect(!FileManager.default.fileExists(atPath: rig.worktree.path))
        await rig.f.manager.waitForWorktreeCleanups(rig.project.id)
        #expect(try await branchExists(rig) == false)
    }
}
