import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `GitExclude.ensureLocalFileExcluded`: `/.percolator.local.json` in the repo's exclude file, once (#248).
@Suite(.timeLimit(.minutes(1))) struct GitExcludeTests {
    static func entries(_ url: URL) -> Int {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return text.components(separatedBy: "\n").filter { $0 == GitExclude.entry }.count
    }

    @Test func addsTheEntryOnceAndGitIgnoresTheFile() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try await GitExclude.ensureLocalFileExcluded(root: repo)
        try await GitExclude.ensureLocalFileExcluded(root: repo)
        let exclude = repo.appending(path: ".git/info/exclude")
        #expect(Self.entries(exclude) == 1)
        try GitFixture.write("{}", to: ".percolator.local.json", in: repo)
        #expect(try await GitFixture.git(["status", "--porcelain"], in: repo).isEmpty)
    }

    @Test func createsInfoAndTheFileWhenMissingAndKeepsLinesApart() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let info = repo.appending(path: ".git/info", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: info)
        try await GitExclude.ensureLocalFileExcluded(root: repo)
        #expect(try String(contentsOf: info.appending(path: "exclude"), encoding: .utf8) == "/.percolator.local.json\n")

        // A file without a trailing newline gets one before the entry.
        try "*.log".write(to: info.appending(path: "exclude"), atomically: true, encoding: .utf8)
        try await GitExclude.ensureLocalFileExcluded(root: repo)
        #expect(try String(contentsOf: info.appending(path: "exclude"), encoding: .utf8) == "*.log\n/.percolator.local.json\n")
    }

    @Test func aCRLFExcludeFileWithTheEntryIsNotAppendedTo() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        let exclude = repo.appending(path: ".git/info/exclude")
        let text = "*.log\r\n/.percolator.local.json\r\n"
        try FileManager.default.createDirectory(at: exclude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: exclude)
        try await GitExclude.ensureLocalFileExcluded(root: repo)
        #expect(try String(contentsOf: exclude, encoding: .utf8) == text)
        #expect(GitExclude.contains(entryIn: text))
        #expect(GitExclude.contains(entryIn: "/.percolator.local.json"))
        #expect(!GitExclude.contains(entryIn: "/.percolator.local.json.bak\r\n"))
    }

    @Test func anAlreadyIgnoredFileLeavesExcludeUntouched() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try GitFixture.write(".percolator.local.json\n", to: ".gitignore", in: repo)
        let exclude = repo.appending(path: ".git/info/exclude")
        let before = try? Data(contentsOf: exclude)
        try await GitExclude.ensureLocalFileExcluded(root: repo)
        #expect((try? Data(contentsOf: exclude)) == before)
    }

    @Test func aWorktreeWritesTheCommonExcludeFile() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let worktree = f.temp.url.appending(path: "wt", directoryHint: .isDirectory)
        try await GitFixture.git(["worktree", "add", "-b", "feature", worktree.path], in: f.repo)
        let project = try await f.manager.addProject(path: worktree.path)
        #expect(project.path == worktree.canonicalized.path)
        _ = try await f.update(project, .tint, user: .set(.string("#000001")))
        #expect(ManagerFixture.value(.tint, in: worktree.appending(path: ".percolator.local.json")) == "#000001")
        #expect(Self.entries(f.repo.appending(path: ".git/info/exclude")) == 1)
        #expect(try await GitFixture.git(["status", "--porcelain"], in: worktree).isEmpty)
    }

    @Test func outsideARepositoryItThrows() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        await #expect(throws: (any Error).self) { try await GitExclude.ensureLocalFileExcluded(root: temp.url) }
    }
}
