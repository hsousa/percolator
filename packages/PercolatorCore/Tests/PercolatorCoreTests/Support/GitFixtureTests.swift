import Foundation
import Testing

/// `GitFixture.write` rewrites in place: an atomic write goes through a sibling temp file that a concurrent diff lists
/// as untracked (#499). Same inode before and after = no temp file was renamed over it.
@Suite(.timeLimit(.minutes(1))) struct GitFixtureTests {
    @Test func writeRewritesAnExistingFileInPlace() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        try GitFixture.write("one\n", to: "README.md", in: temp.url)
        let url = temp.url.appending(path: "README.md")
        let before = try #require(FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? UInt64)

        try GitFixture.write("two, longer\n", to: "README.md", in: temp.url)

        let after = try #require(FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? UInt64)
        #expect(after == before)
        #expect(try String(contentsOf: url, encoding: .utf8) == "two, longer\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.url.path) == ["README.md"])
    }

    @Test func writeCreatesMissingDirectories() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        try GitFixture.write("x\n", to: "a/b/c.txt", in: temp.url)
        #expect(try String(contentsOf: temp.url.appending(path: "a/b/c.txt"), encoding: .utf8) == "x\n")
    }
}
