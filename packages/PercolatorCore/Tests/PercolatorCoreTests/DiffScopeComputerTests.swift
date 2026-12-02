import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1154: where a session's diff starts, the commits since then, and one commit's own diff, against real repositories.
@Suite(.timeLimit(.minutes(1))) struct DiffScopeComputerTests {
    private func head(_ repo: URL) async throws -> String {
        try await GitFixture.git(["rev-parse", "HEAD"], in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func aRootSessionStartsAtItsRecordedHead() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let start = try await head(repo)
        try await GitFixture.commitFile("Committed.txt", in: repo)
        try GitFixture.write("dirty\n", to: "README.md", in: repo)
        let computer = DiffComputer()

        let session = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD", startHead: start)
        #expect(session == DiffBase(revision: start, label: String(start.prefix(7))))
        #expect(try await computer.summary(workspace: repo, base: session).files.map(\.path) == ["Committed.txt", "README.md"])
        let listed = await computer.commits(since: session, workspace: repo)
        #expect(listed.commits.map(\.subject) == ["Committed.txt"])
        #expect(listed.commits.first?.sha == (try await head(repo)))
        #expect(!listed.truncated)

        // Uncommitted: HEAD, as a root session always was.
        let uncommitted = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD")
        #expect(try await computer.summary(workspace: repo, base: uncommitted).files.map(\.path) == ["README.md"])
        #expect(await computer.commits(since: uncommitted, workspace: repo).commits.isEmpty)
    }

    @Test func aDivergedStartUsesItsMergeBaseWithHead() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let root = try await head(repo)
        try await GitFixture.commitFile("Dropped.txt", in: repo)
        let start = try await head(repo)
        // The person resets the checkout and commits something else: the start is no longer HEAD's ancestor.
        try await GitFixture.git(["reset", "--hard", root], in: repo)
        try await GitFixture.commitFile("Other.txt", in: repo)
        let computer = DiffComputer()

        let base = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD", startHead: start)
        #expect(base.revision == root)
        #expect(try await computer.summary(workspace: repo, base: base).files.map(\.path) == ["Other.txt"])
        #expect(await computer.commits(since: base, workspace: repo).commits.map(\.subject) == ["Other.txt"])
    }

    @Test(arguments: [String(repeating: "d", count: 40), "HEAD~1", "--output=/tmp/x", ""])
    func anUnknownOrMalformedStartFallsBackToHead(start: String) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try await GitFixture.commitFile("Later.txt", in: repo)
        let computer = DiffComputer()
        let base = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD", startHead: start)
        #expect(base == DiffBase(revision: try await head(repo), label: "HEAD"))
    }

    @Test func aWorktreeIgnoresAStartAndKeepsItsMergeBase() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let mainHead = try await head(repo)
        try await GitFixture.git(["checkout", "-b", "feature"], in: repo)
        try await GitFixture.commitFile("Feature.txt", in: repo)
        let computer = DiffComputer()
        let base = await computer.base(workspace: repo, isWorktree: true, baseRef: "main", startHead: try await head(repo))
        #expect(base.revision == mainHead)
        #expect(await computer.commits(since: base, workspace: repo).commits.map(\.subject) == ["Feature.txt"])
    }

    @Test func theCommitListIsNewestFirstAndCut() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let start = try await head(repo)
        for index in 1...(DiffCommit.maxListed + 2) {
            try await GitFixture.git(["commit", "--allow-empty", "-m", "c\(index)"], in: repo)
        }
        let computer = DiffComputer()
        let base = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD", startHead: start)
        let listed = await computer.commits(since: base, workspace: repo)
        #expect(listed.commits.count == DiffCommit.maxListed)
        #expect(listed.truncated)
        #expect(listed.commits.first?.subject == "c\(DiffCommit.maxListed + 2)")
        #expect(listed.commits.allSatisfy { DiffCommit.isValidSHA($0.sha) })
    }

    @Test func subjectsAreCleaned() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let start = try await head(repo)
        try await GitFixture.git(["commit", "--allow-empty", "-m", "Ring\u{7} the \u{202E}bell\n\nbody"], in: repo)
        let computer = DiffComputer()
        let base = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD", startHead: start)
        #expect(await computer.commits(since: base, workspace: repo).commits.map(\.subject) == ["Ring the bell"])
    }

    @Test func aCommitDiffsAgainstItsFirstParentAndNotTheWorkTree() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try await GitFixture.git(["checkout", "-b", "side"], in: repo)
        try await GitFixture.commitFile("Side.txt", in: repo)
        try await GitFixture.git(["checkout", "main"], in: repo)
        try await GitFixture.commitFile("Main.txt", in: repo)
        let mainHead = try await head(repo)
        try await GitFixture.git(["merge", "--no-ff", "-m", "merge side", "side"], in: repo)
        let merge = try await head(repo)
        try GitFixture.write("dirty\n", to: "README.md", in: repo)
        let computer = DiffComputer()

        let base = try await computer.commitBase(merge, workspace: repo)
        #expect(base == DiffBase(revision: mainHead, label: String(mainHead.prefix(7)), to: merge))
        let files = try await computer.summary(workspace: repo, base: base).files
        #expect(files.map(\.path) == ["Side.txt"])
        let hunks = try await computer.file(try #require(files.first), workspace: repo, base: base).hunks
        #expect(hunks.flatMap(\.lines).map(\.text) == ["Side.txt"])
    }

    @Test func aRootCommitDiffsAgainstTheEmptyTree() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let first = try await head(repo)
        let computer = DiffComputer()
        let base = try await computer.commitBase(first, workspace: repo)
        #expect(base == DiffBase(revision: DiffComputer.emptyTree, label: "empty", to: first))
        let files = try await computer.summary(workspace: repo, base: base).files
        #expect(files.map(\.path) == ["README.md"])
        #expect(files.first?.status == .added)
    }

    @Test func aCommitFileHashIsStableWhileTheWorkTreeChanges() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try await GitFixture.commitFile("A.txt", in: repo)
        let commit = try await head(repo)
        let computer = DiffComputer()
        let base = try await computer.commitBase(commit, workspace: repo)
        let first = try await computer.summary(workspace: repo, base: base).files.first?.hash
        try GitFixture.write("changed in the work tree\n", to: "A.txt", in: repo)
        // A different size and modification time: a work-tree file's hash would change.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: repo.appending(path: "A.txt").path)
        #expect(try await computer.summary(workspace: repo, base: base).files.first?.hash == first)
    }

    @Test func anUnknownCommitFails() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        await #expect(throws: (any Error).self) {
            _ = try await DiffComputer().commitBase(String(repeating: "e", count: 40), workspace: repo)
        }
    }
}
