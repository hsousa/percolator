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
}
