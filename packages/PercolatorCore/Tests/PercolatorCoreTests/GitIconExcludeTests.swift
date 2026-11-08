import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `GitExclude.ensureIconExcluded` / `removeIconExclude`: `/.percolator/icon.*` (#133).
@Suite(.timeLimit(.minutes(1))) struct GitIconExcludeTests {
    static func exclude(_ repo: URL) -> URL { repo.appending(path: ".git/info/exclude") }

    static func count(_ repo: URL) -> Int {
        let text = (try? String(contentsOf: exclude(repo), encoding: .utf8)) ?? ""
        return text.components(separatedBy: "\n").filter { $0 == GitExclude.iconEntry }.count
    }

    @Test func addsTheEntryOnceAndGitIgnoresTheIcon() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try await GitExclude.ensureIconExcluded(root: repo, path: ".percolator/icon.png")
        try await GitExclude.ensureIconExcluded(root: repo, path: ".percolator/icon.png")
        #expect(Self.count(repo) == 1)
        try GitFixture.write("x", to: ".percolator/icon.png", in: repo)
        #expect(try await GitFixture.git(["status", "--porcelain"], in: repo).isEmpty)
    }

    @Test func removeDropsOnlyThatLine() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try await GitExclude.ensureLocalFileExcluded(root: repo)
        try await GitExclude.ensureIconExcluded(root: repo, path: ".percolator/icon.png")
        try await GitExclude.removeIconExclude(root: repo)
        #expect(Self.count(repo) == 0)
        #expect(GitExcludeTests.entries(Self.exclude(repo)) == 1)
        // Nothing to remove is fine.
        try await GitExclude.removeIconExclude(root: repo)
        #expect(GitExcludeTests.entries(Self.exclude(repo)) == 1)
    }

    @Test func anAlreadyIgnoredIconAddsNothing() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try GitFixture.write(".percolator/\n", to: ".gitignore", in: repo)
        try await GitExclude.ensureIconExcluded(root: repo, path: ".percolator/icon.png")
        #expect(Self.count(repo) == 0)
    }

    /// The probe is the imported file itself: a `.gitignore` ignoring PNGs doesn't stand in for an SVG icon.
    @Test func theProbeIsTheImportedPath() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try GitFixture.write("*.png\n", to: ".gitignore", in: repo)
        try await GitFixture.commitAll("ignore", in: repo)
        try await GitExclude.ensureIconExcluded(root: repo, path: ".percolator/icon.png")
        #expect(Self.count(repo) == 0)
        try await GitExclude.ensureIconExcluded(root: repo, path: ".percolator/icon.svg")
        #expect(Self.count(repo) == 1)
        try GitFixture.write("<svg/>", to: ".percolator/icon.svg", in: repo)
        #expect(try await GitFixture.git(["status", "--porcelain"], in: repo).isEmpty)
    }

    @Test func removeHandlesCRLFLines() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try "# keep\r\n\(GitExclude.iconEntry)\r\n/other\r\n".write(to: Self.exclude(repo), atomically: true, encoding: .utf8)
        try await GitExclude.removeIconExclude(root: repo)
        let text = try String(contentsOf: Self.exclude(repo), encoding: .utf8)
        #expect(!text.contains(GitExclude.iconEntry))
        #expect(text.contains("# keep\r\n"))
        #expect(text.contains("/other"))
    }

    @Test func ensureAfterAFileWithoutTrailingNewlineStartsANewLine() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url)
        try "/other".write(to: Self.exclude(repo), atomically: true, encoding: .utf8)
        try await GitExclude.ensureIconExcluded(root: repo, path: ".percolator/icon.png")
        #expect(try String(contentsOf: Self.exclude(repo), encoding: .utf8) == "/other\n\(GitExclude.iconEntry)\n")
    }

    @Test func aNonRepositoryThrows() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        await #expect(throws: (any Error).self) { try await GitExclude.ensureIconExcluded(root: temp.url, path: ".percolator/icon.png") }
    }
}
