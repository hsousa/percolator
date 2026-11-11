import Foundation
import Testing
@testable import PercolatorCore

/// The source's uncommitted state copied into a fork's new worktree (#147): the tracked diff against HEAD (staged and
/// unstaged, binary included) and untracked files that aren't ignored.
@Suite(.timeLimit(.minutes(1))) struct WorktreeCopyStateTests {
    let service = WorktreeService()

    /// A repo (committed `README.md`, `.gitignore` ignoring `*.log`, `data.bin`, `latin1.txt`, `gone.txt`) and a new
    /// worktree on `fork` from its HEAD.
    func make(_ temp: TempDir) async throws -> (repo: URL, fork: URL) {
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try GitFixture.write("*.log\n", to: ".gitignore", in: repo)
        try Data([0, 1, 2, 255]).write(to: repo.appending(path: "data.bin"))
        try Data([0x63, 0x61, 0x66, 0xE9, 0x0A]).write(to: repo.appending(path: "latin1.txt")) // "caf\xE9\n"
        try GitFixture.write("bye\n", to: "gone.txt", in: repo)
        try await GitFixture.commitAll("base", in: repo)
        let fork = temp.url.appending(path: "fork", directoryHint: .isDirectory)
        try await service.add(repository: repo, path: fork, branch: "fork", baseRef: try await service.headCommit(of: repo))
        return (repo, fork.canonicalized)
    }

    /// Patch files left in `directory` (the failure test's own, so concurrent copies elsewhere can't race it).
    func patchLeftovers(in directory: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Set(names.filter { $0.hasPrefix("percolator-copystate-") })
    }

    @Test func headCommitIsTheFullSHA() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let expected = try await GitFixture.git(["rev-parse", "HEAD"], in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(try await service.headCommit(of: repo) == expected)
        #expect(expected.count == 40)
    }

    @Test func trackedStagedBinaryAndUntrackedChangesArrive() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, fork) = try await make(temp)
        try GitFixture.write("hello\nchanged\n", to: "README.md", in: repo) // unstaged modification
        try GitFixture.write("staged\n", to: "staged.txt", in: repo)
        try await GitFixture.git(["add", "staged.txt"], in: repo) // staged addition
        try Data([9, 8, 7, 0, 255]).write(to: repo.appending(path: "data.bin")) // binary modification
        try GitFixture.write("nested\n", to: "a/b/new.txt", in: repo) // untracked, nested
        try GitFixture.write("#!/bin/sh\n", to: "a/b/tool.sh", in: repo)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.appending(path: "a/b/tool.sh").path) // not-an-executable: mode copy, never run
        try GitFixture.write("noise\n", to: "debug.log", in: repo) // ignored

        try await service.copyWorkingState(from: repo, to: fork)

        #expect(try String(contentsOf: fork.appending(path: "README.md"), encoding: .utf8) == "hello\nchanged\n")
        #expect(try String(contentsOf: fork.appending(path: "staged.txt"), encoding: .utf8) == "staged\n")
        #expect(try Data(contentsOf: fork.appending(path: "data.bin")) == Data([9, 8, 7, 0, 255]))
        #expect(try String(contentsOf: fork.appending(path: "a/b/new.txt"), encoding: .utf8) == "nested\n")
        let mode = try FileManager.default.attributesOfItem(atPath: fork.appending(path: "a/b/tool.sh").path)[.posixPermissions] as? Int
        #expect(mode == 0o755)
        #expect(!FileManager.default.fileExists(atPath: fork.appending(path: "debug.log").path))
        // Staged arrives unstaged.
        #expect(try await GitFixture.git(["diff", "--cached", "--name-only"], in: fork).isEmpty)
        // The source is untouched.
        #expect(try String(contentsOf: repo.appending(path: "README.md"), encoding: .utf8) == "hello\nchanged\n")
        #expect(try await GitFixture.git(["diff", "--cached", "--name-only"], in: repo).contains("staged.txt"))
    }

    @Test func aDeletedTrackedFileIsDeleted() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, fork) = try await make(temp)
        try FileManager.default.removeItem(at: repo.appending(path: "gone.txt"))
        try await service.copyWorkingState(from: repo, to: fork)
        #expect(!FileManager.default.fileExists(atPath: fork.appending(path: "gone.txt").path))
    }

    @Test func nonUTF8TextSurvivesByteForByte() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, fork) = try await make(temp)
        let edited = Data([0x63, 0x61, 0x66, 0xE9, 0x0A, 0x6E, 0xE8, 0x0A]) // "caf\xE9\nn\xE8\n"
        try edited.write(to: repo.appending(path: "latin1.txt"))
        try await service.copyWorkingState(from: repo, to: fork)
        #expect(try Data(contentsOf: fork.appending(path: "latin1.txt")) == edited)
    }

    @Test func spacesAndUnicodeInNamesSurvive() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, fork) = try await make(temp)
        try GitFixture.write("one\n", to: "my dir/caf\u{E9} \u{1F680}.txt", in: repo)
        try GitFixture.write("two\n", to: "r\u{E9}sum\u{E9} notes.md", in: repo)
        try await service.copyWorkingState(from: repo, to: fork)
        #expect(try String(contentsOf: fork.appending(path: "my dir/caf\u{E9} \u{1F680}.txt"), encoding: .utf8) == "one\n")
        #expect(try String(contentsOf: fork.appending(path: "r\u{E9}sum\u{E9} notes.md"), encoding: .utf8) == "two\n")
    }

    @Test func anUntrackedNestedRepositoryIsSkipped() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, fork) = try await make(temp)
        let nested = repo.appending(path: "vendor/inner", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        _ = try await GitFixture.git(["init", "-q"], in: nested)
        try GitFixture.write("inner\n", to: "vendor/inner/file.txt", in: repo)
        try GitFixture.write("plain\n", to: "plain.txt", in: repo)
        try await service.copyWorkingState(from: repo, to: fork)
        #expect(!FileManager.default.fileExists(atPath: fork.appending(path: "vendor/inner").path))
        #expect(try String(contentsOf: fork.appending(path: "plain.txt"), encoding: .utf8) == "plain\n")
    }

    @Test func anUntrackedSymlinkIsCopiedAsASymlink() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, fork) = try await make(temp)
        let outside = temp.url.appending(path: "outside.txt")
        try "outside\n".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: repo.appending(path: "out-link").path, withDestinationPath: outside.path)
        try FileManager.default.createSymbolicLink(atPath: repo.appending(path: "rel-link").path, withDestinationPath: "README.md")
        try await service.copyWorkingState(from: repo, to: fork)
        let manager = FileManager.default
        #expect(try manager.destinationOfSymbolicLink(atPath: fork.appending(path: "out-link").path) == outside.path)
        #expect(try manager.destinationOfSymbolicLink(atPath: fork.appending(path: "rel-link").path) == "README.md")
        let type = try manager.attributesOfItem(atPath: fork.appending(path: "out-link").path)[.type] as? FileAttributeType
        #expect(type == .typeSymbolicLink)
    }

    @Test func aStagedRenameArrivesAsTheNewPath() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, fork) = try await make(temp)
        try await GitFixture.git(["mv", "gone.txt", "renamed.txt"], in: repo)
        try await service.copyWorkingState(from: repo, to: fork)
        #expect(!FileManager.default.fileExists(atPath: fork.appending(path: "gone.txt").path))
        #expect(try String(contentsOf: fork.appending(path: "renamed.txt"), encoding: .utf8) == "bye\n")
    }

    @Test func aCleanSourceChangesNothing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, fork) = try await make(temp)
        try await service.copyWorkingState(from: repo, to: fork)
        #expect(try await GitFixture.git(["status", "--porcelain"], in: fork).isEmpty)
    }

    @Test func anUnreadableUntrackedFileFailsTheCopy() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, fork) = try await make(temp)
        try GitFixture.write("secret\n", to: "locked.txt", in: repo)
        let locked = repo.appending(path: "locked.txt").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked) }
        await #expect(throws: (any Error).self) { try await service.copyWorkingState(from: repo, to: fork) }
    }

    @Test func aPatchThatDoesntApplyFailsAndLeavesNoTempFile() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let (repo, fork) = try await make(temp)
        try GitFixture.write("hello\nchanged\n", to: "README.md", in: repo)
        try GitFixture.write("conflict\n", to: "README.md", in: fork) // destination no longer matches HEAD
        let patches = temp.url.appending(path: "patches", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: patches, withIntermediateDirectories: true)
        await #expect(throws: GitError.self) { try await service.copyWorkingState(from: repo, to: fork, patchDirectory: patches) }
        #expect(patchLeftovers(in: patches).isEmpty)
    }
}
