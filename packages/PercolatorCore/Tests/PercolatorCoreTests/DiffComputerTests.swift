import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct DiffComputerTests {
    private func rootDiff(_ computer: DiffComputer = DiffComputer(), in repo: URL) async throws -> (files: [DiffFileSummary], truncated: Bool) {
        let base = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD")
        return try await computer.summary(workspace: repo, base: base)
    }

    @Test func aCleanRepositoryHasNoChanges() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        #expect(try await rootDiff(in: repo).files.isEmpty)
    }

    @Test func modifiedAddedDeletedRenamedAndUntrackedFiles() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try GitFixture.write("one\ntwo\nthree\nfour\nfive\n", to: "Keep.txt", in: repo)
        try GitFixture.write("gone\n", to: "Gone.txt", in: repo)
        try GitFixture.write("moved line 1\nmoved line 2\nmoved line 3\nmoved line 4\n", to: "Old.txt", in: repo)
        try await GitFixture.commitAll("seed", in: repo)

        try GitFixture.write("one\nTWO\nthree\nfour\nfive\nsix\n", to: "Keep.txt", in: repo)       // +2 -1
        try FileManager.default.removeItem(at: repo.appending(path: "Gone.txt"))                   // deleted
        try await GitFixture.git(["mv", "Old.txt", "New.txt"], in: repo)                           // renamed
        try GitFixture.write("staged\n", to: "Staged.txt", in: repo)
        try await GitFixture.git(["add", "Staged.txt"], in: repo)                                  // added
        try GitFixture.write("a\nb\n", to: "Untracked.txt", in: repo)                              // untracked

        let files = try await rootDiff(in: repo).files
        let byPath = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
        #expect(files.map(\.path) == files.map(\.path).sorted())
        #expect(byPath["Keep.txt"]?.status == .modified)
        #expect(byPath["Keep.txt"]?.additions == 2 && byPath["Keep.txt"]?.deletions == 1)
        #expect(byPath["Gone.txt"]?.status == .deleted)
        #expect(byPath["New.txt"]?.status == .renamed)
        #expect(byPath["New.txt"]?.oldPath == "Old.txt")
        #expect(byPath["Staged.txt"]?.status == .added)
        #expect(byPath["Untracked.txt"]?.status == .untracked)
        #expect(byPath["Untracked.txt"]?.additions == 2)
        #expect(byPath["Untracked.txt"]?.deletions == 0)
        #expect(files.allSatisfy { !$0.hash.isEmpty })
    }

    @Test func theHashChangesWhenAFileChangesAgain() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try GitFixture.write("hello\nworld\n", to: "README.md", in: repo)
        let first = try await rootDiff(in: repo).files[0].hash
        try await Task.sleep(for: .milliseconds(20))
        try GitFixture.write("hello\nWORLD\n", to: "README.md", in: repo) // same counts, different content
        let second = try await rootDiff(in: repo).files[0].hash
        #expect(first != second)
    }

    @Test func binaryFilesAreFlaggedWithoutHunks() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try Data([0, 1, 2, 0, 255]).write(to: repo.appending(path: "blob.bin"))
        let computer = DiffComputer()
        let base = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD")
        let entry = try #require(try await computer.summary(workspace: repo, base: base).files.first)
        #expect(entry.isBinary)
        let file = try await computer.file(entry, workspace: repo, base: base)
        #expect(file.isBinary && file.hunks.isEmpty)
    }

    @Test func aWorktreeSessionComparesAgainstTheMergeBaseAndARootSessionAgainstHead() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try await GitFixture.git(["checkout", "-b", "feature"], in: repo)
        try GitFixture.write("committed\n", to: "Feature.txt", in: repo)
        try await GitFixture.commitAll("work", in: repo)
        try GitFixture.write("dirty\n", to: "README.md", in: repo)

        let computer = DiffComputer()
        let worktreeBase = await computer.base(workspace: repo, isWorktree: true, baseRef: "main")
        #expect(worktreeBase.revision != "HEAD")
        let worktree = try await computer.summary(workspace: repo, base: worktreeBase).files.map(\.path)
        #expect(worktree == ["Feature.txt", "README.md"])

        let rootBase = await computer.base(workspace: repo, isWorktree: false, baseRef: "main")
        // HEAD's commit id, so everything read for one summary reads one commit.
        let head = try await GitFixture.git(["rev-parse", "HEAD"], in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(rootBase == DiffBase(revision: head, label: "HEAD"))
        #expect(try await computer.summary(workspace: repo, base: rootBase).files.map(\.path) == ["README.md"])
    }

    @Test func anUnknownOrOptionLikeBaseRefFallsBackToHead() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let computer = DiffComputer()
        let head = try await GitFixture.git(["rev-parse", "HEAD"], in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(await computer.base(workspace: repo, isWorktree: true, baseRef: "origin/nope") == DiffBase(revision: head, label: "HEAD"))
        #expect(await computer.base(workspace: repo, isWorktree: true, baseRef: "--output=/tmp/x") == DiffBase(revision: head, label: "HEAD"))
    }

    @Test func aRepositoryWithoutCommitsDiffsAgainstTheEmptyTree() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = temp.url.appending(path: "fresh", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try await GitFixture.git(["init", "-b", "main"], in: repo)
        try GitFixture.write("x\n", to: "a.txt", in: repo)
        let computer = DiffComputer()
        let base = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD")
        #expect(base.revision == DiffComputer.emptyTree)
        #expect(try await computer.summary(workspace: repo, base: base).files.map(\.path) == ["a.txt"])
    }

    @Test func fileHunksForTrackedAndUntrackedFiles() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try GitFixture.write("hello\nthere\n", to: "README.md", in: repo)
        try GitFixture.write("n1\nn2\n", to: "New.txt", in: repo)
        let computer = DiffComputer()
        let base = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD")
        let files = try await computer.summary(workspace: repo, base: base).files

        let readme = try await computer.file(try #require(files.first { $0.path == "README.md" }), workspace: repo, base: base)
        try #require(readme.hunks.count == 1)
        #expect(readme.hunks[0].lines.map(\.kind) == [.context, .added])
        #expect(readme.hunks[0].lines.last?.text == "there")
        #expect(readme.hunks[0].lines.last?.newNumber == 2)

        let new = try await computer.file(try #require(files.first { $0.path == "New.txt" }), workspace: repo, base: base)
        try #require(new.hunks.count == 1)
        #expect(new.hunks[0].header == "@@ -0,0 +1,2 @@")
        #expect(new.hunks[0].lines.map(\.text) == ["n1", "n2"])
        #expect(new.hunks[0].lines.allSatisfy { $0.kind == .added && $0.oldNumber == nil })
    }

    @Test func aFileOverTheByteBudgetIsTooLargeAndHasNoHunks() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try GitFixture.write(String(repeating: "0123456789\n", count: 200), to: "big.txt", in: repo)
        let computer = DiffComputer(maxFileBytes: 1_000)
        let base = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD")
        let entry = try #require(try await computer.summary(workspace: repo, base: base).files.first)
        #expect(entry.tooLarge)
        let file = try await computer.file(entry, workspace: repo, base: base)
        #expect(file.tooLarge && file.hunks.isEmpty)
    }

    @Test func theFileListIsCutAtTheCap() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        for index in 0 ..< 5 { try GitFixture.write("x\n", to: "f\(index).txt", in: repo) }
        let (files, truncated) = try await rootDiff(DiffComputer(maxFiles: 3), in: repo)
        #expect(files.map(\.path) == ["f0.txt", "f1.txt", "f2.txt"])
        #expect(truncated)
    }

    @Test func anUntrackedCRLFFileKeepsItsLines() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try GitFixture.write("a\r\nb\r\nc\r\n", to: "crlf.txt", in: repo)
        let computer = DiffComputer()
        let base = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD")
        let entry = try #require(try await computer.summary(workspace: repo, base: base).files.first)
        #expect(entry.additions == 3)
        let file = try await computer.file(entry, workspace: repo, base: base)
        #expect(file.hunks[0].lines.map(\.text) == ["a\r", "b\r", "c\r"])
    }

    @Test func untrackedSymlinksAndNestedRepositoriesAreNeverFollowed() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let outside = temp.url.appending(path: "outside.txt")
        try "secret\nsecret\n".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: repo.appending(path: "link.txt"), withDestinationURL: outside)
        let nested = repo.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try await GitFixture.git(["init", "-b", "main"], in: nested)
        try GitFixture.write("x\n", to: "inner.txt", in: nested)
        try await GitFixture.commitAll("inner", in: nested)

        let computer = DiffComputer()
        let base = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD")
        let files = try await computer.summary(workspace: repo, base: base).files
        #expect(files.map(\.path) == ["link.txt"])
        #expect(files[0].additions == 0 && !files[0].isBinary)
        let file = try await computer.file(files[0], workspace: repo, base: base)
        #expect(file.hunks.isEmpty)
    }

    @Test func readRegularFileNeverFollowsASymlinkOrBlocksOnAFIFO() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let outside = temp.url.appending(path: "outside.txt")
        try "secret\n".write(to: outside, atomically: true, encoding: .utf8)
        let link = temp.url.appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let fifo = temp.url.appending(path: "pipe")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        let plain = temp.url.appending(path: "plain.txt")
        try "one\ntwo\n".write(to: plain, atomically: true, encoding: .utf8)

        #expect(DiffComputer.readRegularFile(at: link, maxBytes: 1024) == .notRegular)
        #expect(DiffComputer.readRegularFile(at: fifo, maxBytes: 1024) == .notRegular)
        #expect(DiffComputer.readRegularFile(at: temp.url, maxBytes: 1024) == .notRegular)
        #expect(DiffComputer.readRegularFile(at: plain, maxBytes: 1024) == .content(Data("one\ntwo\n".utf8)))
        #expect(DiffComputer.readRegularFile(at: plain, maxBytes: 8) == .content(Data("one\ntwo\n".utf8)))
        #expect(DiffComputer.readRegularFile(at: plain, maxBytes: 7) == .tooLarge)
        if case .unreadable = DiffComputer.readRegularFile(at: temp.url.appending(path: "missing"), maxBytes: 8) {} else {
            Issue.record("a missing file should be unreadable")
        }
    }

    @Test func anUntrackedFifoAndAnOverLimitFileAreSummarisedWithoutBeingRead() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        #expect(mkfifo(repo.appending(path: "pipe").path, 0o600) == 0)
        try GitFixture.write(String(repeating: "x\n", count: 100), to: "big.txt", in: repo)
        try GitFixture.write("a\nb\n", to: "small.txt", in: repo)

        let computer = DiffComputer(maxFileBytes: 50)
        let base = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD")
        let files = try await computer.summary(workspace: repo, base: base).files
        let byPath = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
        #expect(byPath["big.txt"]?.tooLarge == true && byPath["big.txt"]?.additions == 0)
        #expect(byPath["small.txt"]?.additions == 2 && byPath["small.txt"]?.tooLarge == false)
        // git itself never lists an untracked FIFO, so it can't reach a read (a FIFO swapped in after listing is
        // `readRegularFile`'s case, tested above) and listing the other files didn't block on it.
        #expect(byPath["pipe"] == nil)
        let big = try #require(byPath["big.txt"])
        #expect(try await computer.file(big, workspace: repo, base: base).tooLarge)
    }

    @Test func oddPathsAreHandled() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        for name in ["-dash.txt", "with space.txt", "caf\u{e9} \u{1F600}.txt"] { try GitFixture.write("x\n", to: name, in: repo) }
        let computer = DiffComputer()
        let base = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD")
        let files = try await computer.summary(workspace: repo, base: base).files
        #expect(files.count == 3)
        for entry in files {
            let file = try await computer.file(entry, workspace: repo, base: base)
            #expect(file.hunks.first?.lines.map(\.text) == ["x"])
        }
    }

    /// `git diff` refreshes stale stat info into the index (taking `index.lock`), which can make an agent's `git commit`
    /// fail; the diff must leave the index alone and still hide a file whose content didn't change.
    @Test func computingTheDiffNeverWritesTheIndex() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try GitFixture.write("same\n", to: "Touched.txt", in: repo)
        try await GitFixture.commitAll("seed", in: repo)
        // Stale stat info, same content: exactly what git's auto-refresh would write back.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: repo.appending(path: "Touched.txt").path)
        try GitFixture.write("hello\nagain\n", to: "README.md", in: repo)
        let index = repo.appending(path: ".git/index")
        let before = try Data(contentsOf: index)

        let computer = DiffComputer()
        let base = await computer.base(workspace: repo, isWorktree: false, baseRef: "HEAD")
        let summary = try await computer.summary(workspace: repo, base: base)
        #expect(summary.files.map(\.path) == ["README.md"])
        let readme = try #require(summary.files.first)
        #expect(try await computer.file(readme, workspace: repo, base: base).hunks.count == 1)

        #expect(try Data(contentsOf: index) == before)
        #expect(!FileManager.default.fileExists(atPath: repo.appending(path: ".git/index.lock").path))
    }
}
