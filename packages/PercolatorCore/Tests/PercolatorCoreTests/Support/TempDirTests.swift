import Foundation
import Testing

@Suite(.timeLimit(.minutes(1))) struct TempDirTests {
    /// The path is gone when `remove` returns; the contents are deleted off the caller's thread, and nothing is left.
    @Test func removeFreesThePathAtOnceAndDeletesEverythingLater() async throws {
        let temp = try TempDir()
        try FileManager.default.createDirectory(at: temp.url.appending(path: "a/b"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: temp.url.appending(path: "a/b/file"))
        let doomed = temp.remove()
        #expect(doomed != temp.url, "moved aside")
        #expect(!FileManager.default.fileExists(atPath: temp.url.path))
        await TempDirTrash.flush()
        #expect(!FileManager.default.fileExists(atPath: doomed.path))
    }

    /// A directory already gone (removed twice, or by the test itself) is no error.
    @Test func removingAMissingDirectoryIsHarmless() async throws {
        let temp = try TempDir()
        temp.remove()
        #expect(temp.remove() == temp.url, "nothing to move aside")
        await TempDirTrash.flush()
        #expect(!FileManager.default.fileExists(atPath: temp.url.path))
    }

    /// Every scratch directory lives under the run's root, never loose in `/tmp` (#607).
    @Test func scratchDirectoriesLiveUnderTheTestRoot() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        #expect(temp.url.deletingLastPathComponent().path == TestRoot.url.canonicalized.path)
    }

    /// Outside `scripts/test.sh` each process gets `pct-<pid>`; roots of dead processes (a crash skips the at-exit
    /// removal) are swept, live ones and unrelated names stay (#607).
    @Test func theFallbackRootIsPerProcessAndSweepsDeadSiblings() async throws {
        let parent = try TempDir()
        defer { parent.remove() }
        let names = ["pct-111", "pct-222", "pct-abc", "percolator-0a1b2c3d"]
        for name in names {
            try FileManager.default.createDirectory(at: parent.url.appending(path: "\(name)/x"), withIntermediateDirectories: true)
        }
        let root = try TestRoot.fallback(in: parent.url, pid: 333) { $0 == 222 }
        #expect(root == parent.url.appending(path: "pct-333", directoryHint: .isDirectory))
        #expect(FileManager.default.fileExists(atPath: root.path))
        let left = try FileManager.default.contentsOfDirectory(atPath: parent.url.path).filter { !$0.hasPrefix(".trash-") }.sorted()
        #expect(left == ["pct-222", "pct-333", "pct-abc", "percolator-0a1b2c3d"])
    }

    /// No Core test makes loose `/tmp/percolator-*` directories: they outlive the run (#607). Use `TempDir`.
    @Test func noTestWritesLooseTmpDirectories() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let needle = "\"/tmp/" + "percolator-"
        var offenders: [String] = []
        let files = FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for file in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where line.contains(needle) {
                offenders.append("\(file.lastPathComponent):\(number + 1)")
            }
        }
        #expect(offenders.isEmpty, "use TempDir: \(offenders)")
    }
}
