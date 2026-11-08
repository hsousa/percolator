import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct WorktreeServiceBranchTests {
    let service = WorktreeService()

    private func fixture() async throws -> (temp: TempDir, repo: URL) {
        let temp = try TempDir()
        let repo = try await GitFixture.makeRepository(in: temp.url)
        return (temp, repo)
    }

    private func worktreePath(_ temp: TempDir, _ name: String) -> URL {
        temp.url.appending(path: "wt/\(name)", directoryHint: .isDirectory)
    }

    // MARK: addExisting

    @Test func addExistingChecksOutTheBranch() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        try await GitFixture.git(["branch", "feature/x"], in: repo)
        let path = worktreePath(temp, "x")
        try await service.addExisting(repository: repo, path: path, branch: "feature/x")
        #expect(try await service.currentBranch(worktree: path) == "feature/x")
        #expect(FileManager.default.fileExists(atPath: path.appending(path: "README.md").path))
    }

    @Test func addExistingOfAMissingBranchThrowsNotCheckedOut() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        let path = worktreePath(temp, "missing")
        do {
            try await service.addExisting(repository: repo, path: path, branch: "nope")
            Issue.record("expected a throw")
        } catch let error as GitError {
            #expect(WorktreeService.isAlreadyCheckedOut(error) == false)
        }
        #expect(FileManager.default.fileExists(atPath: path.path) == false)
    }

    @Test func addExistingOfTheMainCheckoutBranchIsAlreadyCheckedOut() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        do {
            try await service.addExisting(repository: repo, path: worktreePath(temp, "main"), branch: "main")
            Issue.record("expected a throw")
        } catch let error as GitError {
            #expect(WorktreeService.isAlreadyCheckedOut(error))
        }
    }

    @Test func addExistingOfABranchInAnotherWorktreeIsAlreadyCheckedOut() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        try await service.add(repository: repo, path: worktreePath(temp, "a"), branch: "a", baseRef: "HEAD")
        do {
            try await service.addExisting(repository: repo, path: worktreePath(temp, "b"), branch: "a")
            Issue.record("expected a throw")
        } catch let error as GitError {
            #expect(WorktreeService.isAlreadyCheckedOut(error))
        }
    }

    @Test func addExistingTreatsADashNameAsABranchNotAFlag() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        // `-b` would create a branch if it were read as a flag; as a (missing) branch name it just fails.
        for name in ["-b", "--force", "-x"] {
            let path = worktreePath(temp, "dash")
            do {
                try await service.addExisting(repository: repo, path: path, branch: name)
                Issue.record("expected a throw for \(name)")
            } catch let error as GitError {
                #expect(WorktreeService.isAlreadyCheckedOut(error) == false)
            }
        }
        #expect(try await service.localBranches(repository: repo) == ["main"])
    }

    @Test func isAlreadyCheckedOutMatchesBothGitWordings() {
        let old = GitError(arguments: [], status: 128, stderr: "fatal: 'x' is already checked out at '/a'")
        let new = GitError(arguments: [], status: 128, stderr: "fatal: 'x' is already used by worktree at '/a'")
        let other = GitError(arguments: [], status: 128, stderr: "fatal: invalid reference: x")
        #expect(WorktreeService.isAlreadyCheckedOut(old))
        #expect(WorktreeService.isAlreadyCheckedOut(new))
        #expect(WorktreeService.isAlreadyCheckedOut(other) == false)
    }

    // MARK: renameBranch

    @Test func renameBranchMovesTheWorktreeHead() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        let path = worktreePath(temp, "old")
        try await service.add(repository: repo, path: path, branch: "old", baseRef: "HEAD")
        try await service.renameBranch(repository: repo, from: "old", to: "fix/new-name")
        #expect(try await service.branchExists(repository: repo, branch: "old") == false)
        #expect(try await service.branchExists(repository: repo, branch: "fix/new-name"))
        #expect(try await service.currentBranch(worktree: path) == "fix/new-name")
        #expect(try await service.list(repository: repo).contains { $0.path == path.path && $0.branch == "fix/new-name" })
    }

    @Test func renameBranchOntoAnExistingNameThrowsAndChangesNothing() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        try await GitFixture.git(["branch", "a"], in: repo)
        try await GitFixture.git(["branch", "b"], in: repo)
        await #expect(throws: GitError.self) {
            try await service.renameBranch(repository: repo, from: "a", to: "b")
        }
        #expect(try await service.localBranches(repository: repo) == ["a", "b", "main"])
    }

    @Test func renameBranchToAnInvalidNameThrows() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        try await GitFixture.git(["branch", "a"], in: repo)
        for bad in ["bad name", "a..b", "a~1", "", "x.lock", "@"] {
            await #expect(throws: GitError.self) {
                try await service.renameBranch(repository: repo, from: "a", to: bad)
            }
        }
        #expect(try await service.branchExists(repository: repo, branch: "a"))
    }

    @Test func renameBranchToItselfIsANoOp() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        try await GitFixture.git(["branch", "a"], in: repo)
        try await service.renameBranch(repository: repo, from: "a", to: "a")
        #expect(try await service.branchExists(repository: repo, branch: "a"))
    }

    @Test func renameBranchToALeadingDashNameIsNotReadAsAFlag() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        try await GitFixture.git(["branch", "a"], in: repo)
        // git refuses a branch name starting with '-'; it must be refused as a name, never run as `--force`.
        await #expect(throws: GitError.self) {
            try await service.renameBranch(repository: repo, from: "a", to: "--force")
        }
        await #expect(throws: GitError.self) {
            try await service.renameBranch(repository: repo, from: "a", to: "-x")
        }
        #expect(try await service.localBranches(repository: repo) == ["a", "main"])
    }

    @Test func renameBranchOfAMissingBranchThrows() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        await #expect(throws: GitError.self) {
            try await service.renameBranch(repository: repo, from: "ghost", to: "other")
        }
    }

    // MARK: currentBranch

    @Test func currentBranchIsNilWhenDetached() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        let path = worktreePath(temp, "det")
        try await service.add(repository: repo, path: path, branch: "det", baseRef: "HEAD")
        try await GitFixture.git(["checkout", "--detach"], in: path)
        #expect(try await service.currentBranch(worktree: path) == nil)
        #expect(try await service.currentBranch(worktree: repo) == "main")
    }

    @Test func currentBranchOfAMissingPathThrows() async throws {
        let (temp, _) = try await fixture()
        defer { temp.remove() }
        await #expect(throws: (any Error).self) {
            _ = try await service.currentBranch(worktree: temp.url.appending(path: "nowhere", directoryHint: .isDirectory))
        }
    }

    @Test func currentBranchOfANonRepositoryThrows() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        await #expect(throws: GitError.self) {
            _ = try await service.currentBranch(worktree: temp.url)
        }
    }

    // MARK: localBranches

    @Test func localBranchesAreSortedAndKeepSlashes() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        try await GitFixture.git(["branch", "zeta"], in: repo)
        try await GitFixture.git(["branch", "feature/login"], in: repo)
        try await GitFixture.git(["branch", "alpha"], in: repo)
        #expect(try await service.localBranches(repository: repo) == ["alpha", "feature/login", "main", "zeta"])
    }

    @Test func localBranchesIncludeWorktreeBranchesAndExcludeRemoteOnes() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        try await service.add(repository: repo, path: worktreePath(temp, "wt"), branch: "in-wt", baseRef: "HEAD")
        let remote = try await GitFixture.makeRepository(in: temp.url, name: "origin")
        try await GitFixture.git(["branch", "remote-only"], in: remote)
        try await GitFixture.git(["remote", "add", "origin", remote.path], in: repo)
        try await GitFixture.git(["fetch", "origin"], in: repo)
        #expect(try await service.branchExists(repository: repo, branch: "remote-only") == false)
        #expect(try await service.localBranches(repository: repo) == ["in-wt", "main"])
        // The checked-out-in map the manager builds comes from `list` (main checkout included).
        let held = try await service.list(repository: repo).compactMap(\.branch)
        #expect(Set(held) == ["main", "in-wt"])
    }

    @Test func aTagSharingABranchNameDoesNotAmbiguateNames() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        try await GitFixture.git(["branch", "foo"], in: repo)
        try await GitFixture.git(["tag", "foo"], in: repo)
        #expect(try await service.localBranches(repository: repo) == ["foo", "main"])
        let path = worktreePath(temp, "foo")
        try await service.addExisting(repository: repo, path: path, branch: "foo")
        #expect(try await service.currentBranch(worktree: path) == "foo")
    }

    @Test func localBranchesOfARepositoryWithoutCommitsIsEmpty() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        try await Git().run(["init", "-b", "main"], in: temp.url)
        #expect(try await service.localBranches(repository: temp.url) == [])
    }

    @Test func localBranchesOfANonRepositoryThrows() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        await #expect(throws: GitError.self) {
            _ = try await service.localBranches(repository: temp.url)
        }
    }

    // MARK: validation of odd names

    @Test func validationRejectsSpacesAndOtherInvalidCharacters() async throws {
        let (temp, repo) = try await fixture()
        defer { temp.remove() }
        for bad in ["has space", "tab\tname", "a:b", "a?b", "a\\b", "-lead"] {
            await #expect(throws: GitError.self) {
                try await service.validateBranchName(bad, repository: repo)
            }
        }
    }
}
