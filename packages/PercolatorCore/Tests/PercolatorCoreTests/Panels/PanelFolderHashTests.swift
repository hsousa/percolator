import Foundation
import Testing
@testable import PercolatorCore

/// The hash a project panel's approval pins (#1417): stable while nothing changes, different after any change that could
/// change what runs.
@Suite(.timeLimit(.minutes(1))) struct PanelFolderHashTests {
    private func folder(_ temp: TempDir) throws -> URL {
        let folder = temp.url.appending(path: "prs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "lib"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appending(path: "panel.json"))
        try Data("print(1)".utf8).write(to: folder.appending(path: "lib/main.py"))
        return folder
    }

    @Test func theHashIsStableAndIgnoresFinderFiles() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let folder = try folder(temp)
        let first = try PanelFolderHash.hash(of: folder)
        #expect(first.count == 64)
        #expect(try PanelFolderHash.hash(of: folder) == first)
        try Data("x".utf8).write(to: folder.appending(path: ".DS_Store"))
        #expect(try PanelFolderHash.hash(of: folder) == first)
    }

    @Test func everyChangeThatCouldChangeWhatRunsChangesIt() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let folder = try folder(temp)
        var seen = [try PanelFolderHash.hash(of: folder)]
        func expectNew(_ change: String) throws {
            let hash = try PanelFolderHash.hash(of: folder)
            #expect(!seen.contains(hash), "\(change) kept the hash")
            seen.append(hash)
        }
        try Data("print(2)".utf8).write(to: folder.appending(path: "lib/main.py"))
        try expectNew("new bytes")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appending(path: "lib/main.py").path)
        try expectNew("the execute bit")
        try Data().write(to: folder.appending(path: "extra"))
        try expectNew("a new empty file")
        try FileManager.default.createSymbolicLink(atPath: folder.appending(path: "link").path, withDestinationPath: "/bin/sh")
        try expectNew("a symlink")
        try FileManager.default.removeItem(at: folder.appending(path: "link"))
        try FileManager.default.createSymbolicLink(atPath: folder.appending(path: "link").path, withDestinationPath: "/bin/zsh")
        try expectNew("a symlink's target")
        try FileManager.default.moveItem(at: folder.appending(path: "extra"), to: folder.appending(path: "lib/extra"))
        try expectNew("a moved file")
        try FileManager.default.createDirectory(at: folder.appending(path: "empty"), withIntermediateDirectories: false)
        try expectNew("an empty folder")
    }

    @Test func aFIFOCountsWithoutBeingRead() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let folder = try folder(temp)
        let before = try PanelFolderHash.hash(of: folder)
        #expect(mkfifo(folder.appending(path: "pipe").path, 0o600) == 0)
        #expect(try PanelFolderHash.hash(of: folder) != before)
    }

    @Test func aSymlinkIsNeverFollowed() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let folder = try folder(temp)
        let outside = temp.url.appending(path: "outside.txt")
        try Data("a".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(atPath: folder.appending(path: "link").path, withDestinationPath: outside.path)
        let before = try PanelFolderHash.hash(of: folder)
        try Data("b".utf8).write(to: outside)
        #expect(try PanelFolderHash.hash(of: folder) == before)
    }

    @Test func aMissingOrHugeFolderFails() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        #expect(throws: PanelFolderHash.Failure.unreadable(".")) { try PanelFolderHash.hash(of: temp.url.appending(path: "none")) }
        let crowded = temp.url.appending(path: "crowded", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: crowded, withIntermediateDirectories: true)
        for index in 0...PanelFolderHash.maxEntries {
            FileManager.default.createFile(atPath: crowded.appending(path: "f\(index)").path, contents: nil)
        }
        #expect(throws: PanelFolderHash.Failure.tooLarge) { try PanelFolderHash.hash(of: crowded) }
    }
}
