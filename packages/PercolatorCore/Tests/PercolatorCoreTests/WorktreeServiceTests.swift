import Foundation
import Testing
@testable import PercolatorCore

@Suite struct WorktreeServiceTests {
    let service = WorktreeService()

    @Test func parsesPorcelainOutput() {
        let text = """
        worktree /repo
        HEAD 1111111111111111111111111111111111111111
        branch refs/heads/main

        worktree /wt/fix
        HEAD 2222222222222222222222222222222222222222
        detached
        locked reason here

        worktree /wt/gone
        HEAD 3333333333333333333333333333333333333333
        branch refs/heads/gone
        prunable gitdir file points to non-existent location

        """
        let infos = WorktreeService.parsePorcelain(text)
        #expect(infos.map(\.path) == ["/repo", "/wt/fix", "/wt/gone"])
        #expect(infos[0].branch == "main")
        #expect(infos[1].isDetached && infos[1].isLocked && infos[1].branch == nil)
        #expect(infos[2].isPrunable)
    }

    @Test func detectsRepositoriesAndRoots() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let sub = repo.appending(path: "Sources", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        #expect(await service.isRepository(sub))
        #expect(try await service.repositoryRoot(sub).path == repo.path)
        #expect(await service.isRepository(temp.url) == false)
    }

    @Test func addsListsAndRemovesWorktrees() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let path = temp.url.appending(path: "wt/feature", directoryHint: .isDirectory)

        try await service.add(repository: repo, path: path, branch: "feature", baseRef: "HEAD")
        #expect(FileManager.default.fileExists(atPath: path.appending(path: "README.md").path))
        let listed = try await service.list(repository: repo)
        #expect(listed.contains { $0.path == path.path && $0.branch == "feature" })

        #expect(try await service.hasUncommittedChanges(path) == false)
        try "dirty\n".write(to: path.appending(path: "new.txt"), atomically: true, encoding: .utf8)
        #expect(try await service.hasUncommittedChanges(path))

        try await service.remove(repository: repo, path: path, force: true)
        try await service.deleteBranch(repository: repo, branch: "feature", force: true)
        #expect(FileManager.default.fileExists(atPath: path.path) == false)
        #expect(try await service.list(repository: repo).count == 1)
    }

    @Test func detectsUnmergedBranches() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let path = temp.url.appending(path: "wt/feature", directoryHint: .isDirectory)
        try await service.add(repository: repo, path: path, branch: "feature", baseRef: "HEAD")
        #expect(try await service.isBranchMerged(repository: repo, branch: "feature"))

        try "more\n".write(to: path.appending(path: "more.txt"), atomically: true, encoding: .utf8)
        let git = Git()
        try await git.run(["add", "."], in: path)
        try await git.run([
            "-c", "user.name=Percolator", "-c", "user.email=percolator@example.com",
            "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null",
            "commit", "-m", "more",
        ], in: path)
        #expect(try await service.isBranchMerged(repository: repo, branch: "feature") == false)
    }

    @Test func gitFailuresThrowGitError() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        await #expect(throws: GitError.self) {
            try await service.add(repository: repo, path: temp.url.appending(path: "wt/x"), branch: "x", baseRef: "does-not-exist")
        }
    }

    @Test func isTrackedDistinguishesTrackedFiles() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let service = WorktreeService()
        let local = repo.appending(path: ".percolator.local.json")
        try "{}".write(to: local, atomically: true, encoding: .utf8)
        #expect(await service.isTracked(local, repository: repo) == false)
        try await Git().run(["add", "--", local.path], in: repo)
        #expect(await service.isTracked(local, repository: repo) == true)
        #expect(await service.isTracked(repo.appending(path: "README.md"), repository: repo) == true)
    }
}
