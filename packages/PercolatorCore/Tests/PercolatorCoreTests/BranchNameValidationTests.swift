import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct BranchNameValidationTests {
    private func create(_ f: ManagerFixture, _ project: Project, branch: String?) async throws -> Session {
        try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: "Fix Sync", workspace: .newWorktree(branch: branch, baseRef: nil))
        ).session
    }

    @Test(arguments: ["bad name", "a..b", "-x", "x.lock", "a~b", "@", "a//b", "trailing."])
    func createWithABadBranchFailsAndLeavesNothing(branch: String) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let before = await f.store.welcomeState()
        let error = await #expect(throws: ProtocolError.self) { try await create(f, project, branch: branch) }
        #expect(error?.code == .invalidBranchName)
        #expect(error?.message.contains(branch) == true)
        #expect(!FileManager.default.fileExists(atPath: f.paths.worktreesRoot.appending(path: "snout/fix-sync").path))
        let after = await f.store.welcomeState()
        #expect(after.snapshot == before.snapshot)
    }

    @Test(arguments: ["bad name", "a..b", "-x", "x.lock"])
    func previewWithABadBranchFailsWithTheSameCode(branch: String) async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let error = await #expect(throws: ProtocolError.self) {
            try await f.manager.previewWorkspace(
                SessionPreviewParams(projectID: project.id, name: "x", workspace: .newWorktree(branch: branch, baseRef: nil))
            )
        }
        #expect(error?.code == .invalidBranchName)
    }

    @Test func aValidTypedBranchStillWorks() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await create(f, project, branch: "feature/x")
        guard case let .worktree(_, branch?, _, _) = session.workspace else {
            Issue.record("expected a worktree")
            return
        }
        #expect(branch == "feature/x")
    }

    @Test func aDerivedBranchStillWorks() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let session = try await create(f, project, branch: nil)
        guard case let .worktree(_, branch?, _, _) = session.workspace else {
            Issue.record("expected a worktree")
            return
        }
        #expect(branch == "fix-sync")
    }

    @Test func onlyACheckRefFormatVerdictIsAnInvalidName() {
        let args = ["check-ref-format", "--branch", "x"]
        #expect(WorktreeService.isInvalidNameVerdict(GitError(arguments: args, status: 1, stderr: "")))
        #expect(!WorktreeService.isInvalidNameVerdict(GitError(arguments: args, status: 128, stderr: "fatal: not a git repository")))
        #expect(!WorktreeService.isInvalidNameVerdict(GitError(arguments: ["worktree", "add"], status: 1, stderr: "")))
    }

    @Test func aBrokenRepositoryIsGitFailedNotAnInvalidName() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try FileManager.default.removeItem(at: f.repo.appending(path: ".git"))
        let error = await #expect(throws: ProtocolError.self) { try await create(f, project, branch: "feature/x") }
        #expect(error?.code != .invalidBranchName)
    }

    /// `BranchNameRules` is a mirror; git is the authority. They must agree on every name here.
    /// Not listed: "@", which `check-ref-format --branch` echoes back but `git branch`/`worktree add -b` refuse;
    /// the mirror rejects it (the stricter, correct answer for a branch to create).
    @Test func rulesAgreeWithGitCheckRefFormat() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let names = [
            "feature/x-1", "fix_it", "v1.2", "ünï", "a/b/c", "a.b", "x@y", "日本語", "a{b", "@x", "main",
            "", "-x", "bad name", "tab\tname", "del\u{7f}x", "a~b", "a^b", "a:b", "a?b", "a*b", "a[b", "a\\b", "a..b", "a@{b",
            "/a", "a/", "a//b", ".a", "a/.b", "x.lock", "x.lock/y", "a.", "a/.", "a.lock.", "@{",
            "HEAD", "x/HEAD", "head", "a\u{a0}b", "a\u{2003}b", "a\u{3000}b", "a\u{85}b",
        ]
        let service = WorktreeService()
        for name in names {
            let accepted: Bool
            do {
                try await service.validateBranchName(name, repository: f.repo)
                accepted = true
            } catch {
                accepted = false
            }
            #expect((BranchNameRules.violation(name) == nil) == accepted, "disagreement on \(name.debugDescription)")
        }
    }
}
