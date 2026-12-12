import Foundation
import Testing
@testable import PercolatorCore

/// `worktrees.setup.copy`/`link` (#1374, ADR 0047): confined to the project root and the worktree, existing files kept.
@Suite(.timeLimit(.minutes(1))) struct WorktreeSetupFilesTests {
    private struct Fixture {
        let temp: TempDir
        let root: URL
        let worktree: URL
        let outside: URL

        init() throws {
            temp = try TempDir()
            root = temp.url.appending(path: "repo", directoryHint: .isDirectory)
            worktree = temp.url.appending(path: "wt", directoryHint: .isDirectory)
            outside = temp.url.appending(path: "outside", directoryHint: .isDirectory)
            for directory in [root, worktree, outside] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
        }

        func write(_ text: String, _ path: String, in base: URL? = nil) throws {
            let url = (base ?? root).appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }

        func read(_ path: String, in base: URL? = nil) -> String? {
            try? String(contentsOf: (base ?? worktree).appending(path: path), encoding: .utf8)
        }
    }

    @Test(arguments: ["", "/etc/passwd", "~/.ssh/id_rsa", "../secret", "a/../../b", ".", ":(top)x", "a/./.."])
    func unsafeEntriesAreRefused(_ entry: String) {
        #expect(WorktreeSetupFiles.refusal(of: entry) != nil)
    }

    @Test(arguments: [".env", "apps/*/.env.local", "node_modules", "config/local.json"])
    func relativeEntriesAreAllowed(_ entry: String) {
        #expect(WorktreeSetupFiles.refusal(of: entry) == nil)
    }

    @Test func copiesFilesIntoTheWorktreeKeepingExistingOnes() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write("A=1", ".env")
        try f.write("B=2", "apps/web/.env.local")
        try f.write("mine", "apps/web/.env.local", in: f.worktree)
        let notices = WorktreeSetupFiles.copy([".env", "apps/web/.env.local"], from: f.root, to: f.worktree)
        #expect(notices.isEmpty)
        #expect(f.read(".env") == "A=1")
        #expect(f.read("apps/web/.env.local") == "mine")
    }

    @Test func aCopyIntoASymlinkedFolderLeavingTheWorktreeIsRefused() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write("x", "conf/key")
        try FileManager.default.createSymbolicLink(at: f.worktree.appending(path: "conf"), withDestinationURL: f.outside)
        let notices = WorktreeSetupFiles.copy(["conf/key"], from: f.root, to: f.worktree)
        #expect(notices.count == 1)
        #expect(!FileManager.default.fileExists(atPath: f.outside.appending(path: "key").path))
    }

    @Test func aSymlinkedSourceIsCopiedAsALinkNeverFollowed() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write("secret", "s", in: f.outside)
        try FileManager.default.createSymbolicLink(at: f.root.appending(path: ".env"), withDestinationURL: f.outside.appending(path: "s"))
        _ = WorktreeSetupFiles.copy([".env"], from: f.root, to: f.worktree)
        let copied = f.worktree.appending(path: ".env")
        let attributes = try FileManager.default.attributesOfItem(atPath: copied.path)
        #expect(attributes[.type] as? FileAttributeType == .typeSymbolicLink)
    }

    @Test func linksPointAtTheProjectRootsCopy() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write("x", "node_modules/pkg/index.js")
        let notices = WorktreeSetupFiles.link(["node_modules"], from: f.root, to: f.worktree)
        #expect(notices.isEmpty)
        let destination = try FileManager.default.destinationOfSymbolicLink(atPath: f.worktree.appending(path: "node_modules").path)
        #expect(URL(fileURLWithPath: destination).standardizedFileURL.path == f.root.appending(path: "node_modules").standardizedFileURL.path)
        #expect(f.read("node_modules/pkg/index.js") == "x")
    }

    @Test func anExistingLinkTargetIsKeptQuietly() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write("x", "node_modules/a")
        try f.write("mine", "node_modules/b", in: f.worktree)
        #expect(WorktreeSetupFiles.link(["node_modules"], from: f.root, to: f.worktree).isEmpty)
        #expect(f.read("node_modules/b") == "mine")
    }

    @Test func aMissingLinkSourceIsANotice() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let notices = WorktreeSetupFiles.link(["node_modules"], from: f.root, to: f.worktree)
        #expect(notices.count == 1)
        #expect(!FileManager.default.fileExists(atPath: f.worktree.appending(path: "node_modules").path))
    }

    @Test func aLinkWhoseSourceResolvesOutsideTheRootIsRefused() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try FileManager.default.createSymbolicLink(at: f.root.appending(path: "ssh"), withDestinationURL: f.outside)
        let notices = WorktreeSetupFiles.link(["ssh"], from: f.root, to: f.worktree)
        #expect(notices.count == 1)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: f.worktree.appending(path: "ssh").path)) == nil)
    }

    @Test func aRefusedLinkEntryIsANotice() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let notices = WorktreeSetupFiles.link(["../outside"], from: f.root, to: f.worktree)
        #expect(notices.count == 1)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: f.worktree.appending(path: "outside").path)) == nil)
    }

    @Test func copyMakesMissingParentFolders() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write("k", "deep/nested/key")
        #expect(WorktreeSetupFiles.copy(["deep/nested/key"], from: f.root, to: f.worktree).isEmpty)
        #expect(f.read("deep/nested/key") == "k")
    }

    @Test func aRefusedCopyEntryIsANotice() {
        #expect(WorktreeSetupFiles.copy(["../secret"], from: URL(fileURLWithPath: "/nonexistent/repo"), to: URL(fileURLWithPath: "/nonexistent/wt")).count == 1)
    }

    @Test func aLinkThroughAFileInTheWorktreeIsANotice() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write("x", "apps/web/node_modules/a")
        try f.write("file", "apps", in: f.worktree)
        let notices = WorktreeSetupFiles.link(["apps/web/node_modules"], from: f.root, to: f.worktree)
        #expect(notices.count == 1)
        #expect(f.read("apps") == "file")
    }
}
