import Foundation
@testable import PercolatorUI
import Testing

/// What Share hands the share sheet (#479): the bytes in a file named as the original, one folder per export.
@Suite(.timeLimit(.minutes(1))) struct SharedFileExportTests {
    private func root() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "shared-file-export-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @Test func theBytesAreWrittenUnderTheFilesOwnName() throws {
        let export = SharedFileExport(root: root())
        defer { export.removeAll() }
        let url = try export.write(Data("hello".utf8), name: "notes.md")
        #expect(url.lastPathComponent == "notes.md")
        #expect(try Data(contentsOf: url) == Data("hello".utf8))
        let again = try export.write(Data("again".utf8), name: "notes.md")
        #expect(again != url, "each export its own folder: a share sheet still reading the first keeps it")
        #expect(try Data(contentsOf: url) == Data("hello".utf8))
    }

    @Test(arguments: [
        ("docs/spec.md", "spec.md"), ("/tmp/out/cv.pdf", "cv.pdf"), ("", "File"), ("/", "File"), (".", "File"), ("..", "File"),
    ])
    func theNameIsTheLastComponentNeverAPath(stored: String, expected: String) {
        #expect(SharedFileExport.fileName(stored) == expected)
    }

    /// A write that finished after its owner went: only that export goes, and nothing outside the root.
    @Test func removeDeletesOneExportOnly() throws {
        let export = SharedFileExport(root: root())
        defer { export.removeAll() }
        let first = try export.write(Data([1]), name: "a.png")
        let second = try export.write(Data([2]), name: "b.png")
        export.remove(first)
        #expect(!FileManager.default.fileExists(atPath: first.deletingLastPathComponent().path))
        #expect(FileManager.default.fileExists(atPath: second.path))
        let outside = SharedFileExport(root: root())
        defer { outside.removeAll() }
        let theirs = try outside.write(Data([3]), name: "c.png")
        export.remove(theirs)
        #expect(FileManager.default.fileExists(atPath: theirs.path), "another root's file is left alone")
    }

    @Test func removeAllDeletesEveryExport() throws {
        let export = SharedFileExport(root: root())
        let first = try export.write(Data([1]), name: "a.png")
        let second = try export.write(Data([2]), name: "b.png")
        export.removeAll()
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(!FileManager.default.fileExists(atPath: second.path))
        #expect(!FileManager.default.fileExists(atPath: export.root.path))
    }
}
