import Foundation
import Testing
@testable import PercolatorCore

/// `disk.reclaim`'s deletions and simulator cache finding (#804).
@Suite(.timeLimit(.minutes(1))) struct ReclaimDeletionTests {
    static func write(_ bytes: Int, at path: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 3, count: bytes).write(to: url)
    }

    @Test func aFolderThatCantBeDeletedCountsNothing() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let parent = temp.url.appending(path: "locked").path
        let gone = temp.url.appending(path: "free/blob").path
        try Self.write(50_000, at: parent + "/child/blob")
        try Self.write(50_000, at: gone)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent) }

        let refused = ReclaimDeletion.folders([parent + "/child"])
        #expect(!refused.removedAny && refused.bytes == 0)
        #expect(FileManager.default.fileExists(atPath: parent + "/child"), "the read-only parent keeps the folder")
        let removed = ReclaimDeletion.folders([temp.url.appending(path: "free").path])
        #expect(removed.removedAny && removed.bytes >= 50_000)
    }

    @Test func simulatorCachesAreFoundWithinEightLevelsOnly() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let device = temp.url.appending(path: "Devices/U", directoryHint: .isDirectory)
        let data = device.appending(path: "data").path
        // Level 8 under `data`: found. Level 9: past the limit.
        let shallow = data + "/1/2/3/4/5/6/7/com.apple.coresymbolicationd"
        let deep = data + "/1/2/3/4/5/6/7/8/PRBPosterExtensionDataStore"
        try Self.write(10, at: shallow + "/blob")
        try Self.write(10, at: deep + "/blob")
        // A link to a cache is never followed.
        try FileManager.default.createSymbolicLink(atPath: data + "/PRBPosterExtensionDataStore", withDestinationPath: shallow)

        #expect(SimulatorCaches.folders(inDevice: device) == [URL(fileURLWithPath: shallow).path])
        #expect(SimulatorCaches.folders(inDevice: temp.url.appending(path: "Devices/missing")).isEmpty)
    }
}
