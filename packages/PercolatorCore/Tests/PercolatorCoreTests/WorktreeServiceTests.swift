import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct WorktreeServiceTests {
    let service = WorktreeService()

    /// `git worktree list --porcelain -z` output: each field NUL-terminated, an empty field ends a record.
    private static func zRecords(_ records: [[String]]) -> String {
        records.map { $0.map { $0 + "\0" }.joined() + "\0" }.joined()
    }

    @Test func parsesPorcelainOutput() throws {
        let text = Self.zRecords([
            ["worktree /repo.git", "bare"],
            ["worktree /repo", "HEAD 1111111111111111111111111111111111111111", "branch refs/heads/main"],
            ["worktree /wt/fix", "HEAD 2222222222222222222222222222222222222222", "detached", "locked reason\nover lines"],
            ["worktree /wt/plain-lock", "HEAD 4444444444444444444444444444444444444444", "branch refs/heads/held", "locked"],
            [
                "worktree /wt/gone", "HEAD 3333333333333333333333333333333333333333", "branch refs/heads/gone",
                "prunable gitdir file points to non-existent location"
            ],
        ])
        let infos = WorktreeService.parsePorcelain(text)
        try #require(infos.map(\.path) == ["/repo.git", "/repo", "/wt/fix", "/wt/plain-lock", "/wt/gone"])
        #expect(infos[0].isBare && infos[0].head == nil && infos[0].branch == nil && !infos[0].isDetached)
        #expect(infos[1].branch == "main" && infos[1].head == "1111111111111111111111111111111111111111")
        #expect(!infos[1].isBare && !infos[1].isLocked && !infos[1].isPrunable && !infos[1].isDetached)
        #expect(infos[2].isDetached && infos[2].isLocked && infos[2].branch == nil && !infos[2].isPrunable)
        #expect(infos[3].isLocked && infos[3].branch == "held" && !infos[3].isDetached)
        #expect(infos[4].isPrunable && infos[4].branch == "gone" && !infos[4].isLocked)
    }

    @Test func parsesPathsContainingNewlinesAndSpaces() throws {
        let text = Self.zRecords([
            ["worktree /wt/odd\nname", "HEAD 1111111111111111111111111111111111111111", "branch refs/heads/odd"],
            ["worktree /wt/with space", "HEAD 2222222222222222222222222222222222222222", "detached"],
            ["worktree  leading", "bare"],
        ])
        let infos = WorktreeService.parsePorcelain(text)
        try #require(infos.map(\.path) == ["/wt/odd\nname", "/wt/with space", " leading"])
        #expect(infos[0].branch == "odd" && infos[1].isDetached)
    }

    @Test func parsesEmptyOutput() {
        #expect(WorktreeService.parsePorcelain("").isEmpty)
    }

    @Test func listRoundTripsWorktreePathsWithNewlinesAndSpaces() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let newline = temp.url.appending(path: "wt/odd\nname", directoryHint: .isDirectory)
        let spaced = temp.url.appending(path: "wt/with space", directoryHint: .isDirectory)
        try await service.add(repository: repo, path: newline, branch: "odd", baseRef: "HEAD")
        try await service.add(repository: repo, path: spaced, branch: "spaced", baseRef: "HEAD")

        let listed = try await service.list(repository: repo)
        #expect(listed.count == 3)
        #expect(listed.contains { $0.path == newline.path && $0.branch == "odd" })
        #expect(listed.contains { $0.path == spaced.path && $0.branch == "spaced" })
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

    /// A repo with `origin`, and a worktree `feature` one commit ahead that was pushed as the remote's `main` (#656):
    /// the main checkout's `HEAD` never moved.
    private func pushedFeature(in temp: TempDir) async throws -> (repo: URL, worktree: URL) {
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try await GitFixture.addOrigin(to: repo)
        let path = temp.url.appending(path: "wt/feature", directoryHint: .isDirectory)
        try await service.add(repository: repo, path: path, branch: "feature", baseRef: "HEAD")
        try await GitFixture.commitFile("work.txt", in: path)
        try await GitFixture.git(["push", "origin", "feature:main"], in: path)
        return (repo, path)
    }

    private func tip(_ branch: String, in repo: URL) async throws -> String {
        try await GitFixture.git(["rev-parse", "refs/heads/\(branch)"], in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func aBranchPushedToTheBasesUpstreamIsMergedUntilItMovesAhead() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, path) = try await pushedFeature(in: temp)
        #expect(try await GitFixture.git(["branch", "--list", "--merged", "HEAD", "feature"], in: repo).isEmpty)
        let base = try await service.headCommit(of: repo)
        // `HEAD`, a branch, a remote-tracking ref, and a commit (what a fork stores): each lands on `origin/main`.
        for baseRef in ["HEAD", "main", "origin/main", "refs/remotes/origin/main", base] {
            #expect(try await service.mergedTip(repository: repo, branch: "feature", baseRef: baseRef) == tip("feature", in: repo), "\(baseRef)")
        }
        #expect(try await service.isBranchMerged(repository: repo, branch: "feature"))

        try await GitFixture.commitFile("later.txt", in: path)
        for baseRef in ["HEAD", "main", "origin/main", base] {
            #expect(try await service.mergedTip(repository: repo, branch: "feature", baseRef: baseRef) == nil, "\(baseRef)")
        }
    }

    @Test func withoutARemoteTargetOnlyTheHeadRuleCounts() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, _) = try await pushedFeature(in: temp)
        let base = try await service.headCommit(of: repo)
        // The main checkout on a branch that tracks nothing, no `origin/HEAD`: a commit, a local branch, a missing ref
        // and a name git reads as an option give no remote ref; a local ref never proves anything landed.
        try await GitFixture.git(["switch", "-c", "local-only"], in: repo)
        for baseRef in ["HEAD", "local-only", base, "gone", "--all"] {
            #expect(try await service.isBranchMerged(repository: repo, branch: "feature", baseRef: baseRef) == false, "\(baseRef)")
        }
        // The base's own upstream still counts while the main checkout is elsewhere.
        #expect(try await service.isBranchMerged(repository: repo, branch: "feature", baseRef: "main"))
        try await GitFixture.git(["switch", "--detach"], in: repo)
        #expect(try await service.isBranchMerged(repository: repo, branch: "feature", baseRef: "HEAD") == false)
        // Merged locally into `HEAD`: merged whatever the remote says.
        try await GitFixture.git(["merge", "--ff-only", "feature"], in: repo)
        #expect(try await service.isBranchMerged(repository: repo, branch: "feature", baseRef: "gone"))
    }

    @Test func theRemotesDefaultBranchCountsOnceTheMainCheckoutMovedOn() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, _) = try await pushedFeature(in: temp)
        try await GitFixture.git(["switch", "-c", "release"], in: repo)
        try await GitFixture.git(["push", "-u", "origin", "release"], in: repo)
        try await GitFixture.git(["commit", "--allow-empty", "-m", "release only"], in: repo)
        try await GitFixture.git(["push", "origin", "release"], in: repo)
        // `HEAD` now means `release`, which never had the branch.
        #expect(try await service.isBranchMerged(repository: repo, branch: "feature", baseRef: "HEAD") == false)
        try await GitFixture.git(["remote", "set-head", "origin", "main"], in: repo)
        #expect(try await service.isBranchMerged(repository: repo, branch: "feature", baseRef: "HEAD"))
    }

    @Test func aNonForcedDeleteTakesAVerifiedTipOnlyOnceNoWorktreeHoldsIt() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, path) = try await pushedFeature(in: temp)
        let verified = try #require(try await service.mergedTip(repository: repo, branch: "feature"))
        // Still checked out in its worktree: refused even with a verified tip.
        await #expect(throws: GitError.self) {
            try await service.deleteBranch(repository: repo, branch: "feature", force: false, verifiedTip: verified)
        }
        try await service.remove(repository: repo, path: path, force: false)
        // `branch -d` alone (no verified tip) refuses what it can't see merged.
        await #expect(throws: GitError.self) { try await service.deleteBranch(repository: repo, branch: "feature", force: false) }
        #expect(try await service.branchExists(repository: repo, branch: "feature"))
        try await service.deleteBranch(repository: repo, branch: "feature", force: false, verifiedTip: verified)
        #expect(try await service.branchExists(repository: repo, branch: "feature") == false)
    }

    @Test func aNonForcedDeleteKeepsABranchThatMovedSinceItWasVerified() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, path) = try await pushedFeature(in: temp)
        let verified = try #require(try await service.mergedTip(repository: repo, branch: "feature"))
        try await GitFixture.commitFile("later.txt", in: path)
        try await service.remove(repository: repo, path: path, force: false)
        await #expect(throws: GitError.self) {
            try await service.deleteBranch(repository: repo, branch: "feature", force: false, verifiedTip: verified)
        }
        #expect(try await service.branchExists(repository: repo, branch: "feature"))
        try await service.deleteBranch(repository: repo, branch: "feature", force: true)
        #expect(try await service.branchExists(repository: repo, branch: "feature") == false)
    }

    /// `branch -d` judges a branch with an upstream of its own by that upstream: behind `origin/main` it refuses.
    @Test func aBranchWithAStaleUpstreamOfItsOwnGoesWithItsTrackingConfig() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try await GitFixture.addOrigin(to: repo)
        let path = temp.url.appending(path: "wt/feat", directoryHint: .isDirectory)
        try await service.add(repository: repo, path: path, branch: "feat", baseRef: "HEAD")
        try await GitFixture.commitFile("one.txt", in: path)
        try await GitFixture.git(["push", "-u", "origin", "feat"], in: path)
        try await GitFixture.commitFile("two.txt", in: path)
        try await GitFixture.git(["push", "origin", "feat:main"], in: path)
        try await service.remove(repository: repo, path: path, force: false)
        let verified = try #require(try await service.mergedTip(repository: repo, branch: "feat"))
        await #expect(throws: GitError.self) { try await service.deleteBranch(repository: repo, branch: "feat", force: false) }

        try await service.deleteBranch(repository: repo, branch: "feat", force: false, verifiedTip: verified)
        #expect(try await service.branchExists(repository: repo, branch: "feat") == false)
        let config = try await GitFixture.git(["config", "--list", "--local"], in: repo)
        #expect(!config.contains("branch.feat."), "\(config)")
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

    /// The index holds `.Percolator.Local.json`, the working copy the exact name: still tracked (#516).
    @Test func isTrackedIgnoresLetterCase() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let service = WorktreeService()
        let variant = repo.appending(path: ".Percolator.Local.json")
        try "{}".write(to: variant, atomically: true, encoding: .utf8)
        try await Git().run(["add", "--", variant.path], in: repo)
        let local = repo.appending(path: ".percolator.local.json")
        try FileManager.default.moveItem(at: variant, to: repo.appending(path: "renamed.tmp"))
        try FileManager.default.moveItem(at: repo.appending(path: "renamed.tmp"), to: local)
        #expect(await service.isTracked(local, repository: repo) == true)
        #expect(await service.isTracked(repo.appending(path: "other.json"), repository: repo) == false)
    }
}
