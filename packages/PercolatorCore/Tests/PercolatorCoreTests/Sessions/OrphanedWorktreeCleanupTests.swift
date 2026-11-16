import Foundation
import Testing
@testable import PercolatorCore

/// `removeOrphanedWorktree`'s last resort: a directory git left without registering it goes only while empty (on
/// `BlockingIO`, #761).
@Suite(.timeLimit(.minutes(1))) struct OrphanedWorktreeCleanupTests {
    @Test func anEmptyUnregisteredDirectoryIsRemoved() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let leftover = f.temp.url.appending(path: "leftover", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: false)
        await f.manager.removeOrphanedWorktree(repository: f.repo, path: leftover, branch: nil)
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
    }

    @Test func aDirectoryWithContentsIsKept() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let leftover = f.temp.url.appending(path: "leftover", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: false)
        try Data("keep".utf8).write(to: leftover.appending(path: "note.txt"))
        await f.manager.removeOrphanedWorktree(repository: f.repo, path: leftover, branch: nil)
        #expect(FileManager.default.fileExists(atPath: leftover.appending(path: "note.txt").path))
    }
}
