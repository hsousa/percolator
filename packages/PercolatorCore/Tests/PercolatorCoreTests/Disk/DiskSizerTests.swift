import Darwin
import Foundation
import Testing
@testable import PercolatorCore

/// `disk.usage` sizes (#804): allocated bytes on a temp tree, links never followed, hard links once, nested checkouts out.
@Suite(.timeLimit(.minutes(1))) struct DiskSizerTests {
    /// What `lstat` says `path` itself takes.
    static func blocks(_ path: String) -> Int64 {
        var info = stat()
        return lstat(path, &info) == 0 ? Int64(info.st_blocks) * 512 : -1
    }

    static func write(_ bytes: Int, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
    }

    @Test func aTreeSumsEveryEntrysBlocks() throws {
        let temp = try TempDir()
        let root = temp.url.appending(path: "tree", directoryHint: .isDirectory)
        let big = root.appending(path: "a/big.bin")
        let small = root.appending(path: "a/b/small.txt")
        try Self.write(300_000, to: big)
        try Self.write(10, to: small)
        let expected = [root, root.appending(path: "a"), root.appending(path: "a/b"), big, small].map { Self.blocks($0.path) }.reduce(0, +)
        #expect(DiskSizer.allocatedBytes(of: root.path) == expected)
        #expect(DiskSizer.allocatedBytes(of: root.path) >= 300_000)
        // A single file is its own size.
        #expect(DiskSizer.allocatedBytes(of: big.path) == Self.blocks(big.path))
    }

    @Test func aSymbolicLinkCountsAsItselfNeverItsTarget() throws {
        let temp = try TempDir()
        let outside = temp.url.appending(path: "outside/huge.bin")
        try Self.write(2_000_000, to: outside)
        let root = temp.url.appending(path: "tree", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: root.appending(path: "file-link").path, withDestinationPath: outside.path)
        try FileManager.default.createSymbolicLink(
            atPath: root.appending(path: "dir-link").path, withDestinationPath: outside.deletingLastPathComponent().path)
        #expect(DiskSizer.allocatedBytes(of: root.path) < 1_000_000)
        // A link given as the root is not followed either.
        #expect(DiskSizer.allocatedBytes(of: root.appending(path: "dir-link").path) < 1_000_000)
    }

    @Test func aHardLinkedFileCountsOnce() throws {
        let temp = try TempDir()
        let root = temp.url.appending(path: "tree", directoryHint: .isDirectory)
        let original = root.appending(path: "one.bin")
        try Self.write(500_000, to: original)
        let single = DiskSizer.allocatedBytes(of: root.path)
        try FileManager.default.linkItem(at: original, to: root.appending(path: "two.bin"))
        #expect(DiskSizer.allocatedBytes(of: root.path) == single)
    }

    @Test func nestedCheckoutsAreLeftOutOnRequest() throws {
        let temp = try TempDir()
        let root = temp.url.appending(path: "tree", directoryHint: .isDirectory)
        try Self.write(10, to: root.appending(path: ".git/HEAD"))
        try Self.write(400_000, to: root.appending(path: "nested/wt/payload.bin"))
        try Self.write(10, to: root.appending(path: "nested/wt/.git"))
        let all = DiskSizer.allocatedBytes(of: root.path)
        let own = DiskSizer.allocatedBytes(of: root.path, skipNestedCheckouts: true)
        #expect(all >= 400_000)
        #expect(own < 100_000)
        // The root's own `.git` still counts.
        #expect(own > 0)
    }

    @Test func aMissingPathIsZero() throws {
        let temp = try TempDir()
        #expect(DiskSizer.allocatedBytes(of: temp.url.appending(path: "gone").path) == 0)
    }
}
