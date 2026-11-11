import Foundation
import Slots
import Synchronization
import Testing
@testable import PercolatorCore

/// Records each `simctl delete` and answers per udid (default success).
final class SimctlRunner: CommandRunning, @unchecked Sendable {
    private let state = Mutex<[[String]]>([])
    var replies: [String: CommandResult] = [:]
    var throwing: Set<String> = []
    var defaultsOutput = CommandResult(status: 1, stdout: "", stderr: "")
    var simctlCalls: [[String]] { state.withLock { $0 } }

    func run(
        _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
    ) async throws -> CommandResult {
        if executable.lastPathComponent == "defaults" { return defaultsOutput }
        state.withLock { $0.append(arguments) }
        if throwing.contains(arguments.last ?? "") { throw CommandTimedOut(timeout: .seconds(60)) }
        return replies[arguments.last ?? ""] ?? CommandResult(status: 0, stdout: "", stderr: "")
    }
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct WorktreeArtifactCleanerTests {
    struct Rig {
        let temp: TempDir
        init() throws { temp = try TempDir() }
        var derived: URL { temp.url.appending(path: "DerivedData", directoryHint: .isDirectory) }
        var home: URL { temp.url.appending(path: "home", directoryHint: .isDirectory) }
        var registry: SimRegistry { SimRegistry(root: temp.url.appending(path: "xcslot", directoryHint: .isDirectory)) }
        var worktree: String { temp.url.appending(path: "wt").path }

        func folder(_ name: String, workspace: String?, rawPlist: Data? = nil) throws {
            let dir = derived.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let rawPlist {
                try rawPlist.write(to: dir.appending(path: "info.plist"))
            } else if let workspace {
                try Self.plist(["WorkspacePath": workspace]).write(to: dir.appending(path: "info.plist"))
            }
        }

        static func plist(_ value: [String: Any]) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
        }

        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: derived.appending(path: name).path) }

        func cleaner(_ runner: SimctlRunner = SimctlRunner(), derivedData: (@Sendable () -> URL?)? = nil) -> WorktreeArtifactCleaner {
            let registry = registry
            return WorktreeArtifactCleaner(derivedData: derivedData, home: home, sims: { registry }, runner: runner)
        }
    }

    @Test func deletesOnlyDerivedDataOfTheWorktree() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.folder("match", workspace: rig.worktree + "/App.xcworkspace")
        try rig.folder("exact", workspace: rig.worktree)
        try rig.folder("sibling", workspace: rig.worktree + "2/App.xcodeproj")
        try rig.folder("other", workspace: "/elsewhere/App.xcodeproj")
        try rig.folder("noplist", workspace: nil)
        try rig.folder("corrupt", workspace: nil, rawPlist: Data("not a plist".utf8))
        try rig.folder("wrongtype", workspace: nil, rawPlist: Rig.plist(["WorkspacePath": 3]))
        let derived = rig.derived
        await rig.cleaner(derivedData: { derived }).clean(worktree: rig.worktree)
        #expect(!rig.exists("match"))
        #expect(!rig.exists("exact"))
        for kept in ["sibling", "other", "noplist", "corrupt", "wrongtype"] { #expect(rig.exists(kept), "\(kept)") }
    }

    @Test func honoursTheCustomLocationFromDefaults() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.folder("match", workspace: rig.worktree + "/A.xcodeproj")
        let runner = SimctlRunner()
        runner.defaultsOutput = CommandResult(status: 0, stdout: rig.derived.path + "\n", stderr: "")
        await rig.cleaner(runner).clean(worktree: rig.worktree)
        #expect(!rig.exists("match"))
    }

    @Test func aRelativeCustomLocationFallsBackToTheDefaultUnderHome() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let folder = rig.home.appending(path: "Library/Developer/Xcode/DerivedData/match", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Rig.plist(["WorkspacePath": rig.worktree + "/A.xcodeproj"]).write(to: folder.appending(path: "info.plist"))
        let runner = SimctlRunner()
        runner.defaultsOutput = CommandResult(status: 0, stdout: "relative/dd\n", stderr: "")
        await rig.cleaner(runner).clean(worktree: rig.worktree)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func aMissingDerivedDataFolderIsANoOp() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let derived = rig.derived
        await rig.cleaner(derivedData: { derived }).clean(worktree: rig.worktree)
        #expect(!FileManager.default.fileExists(atPath: derived.path))
    }

    @Test func deletesSimulatorsInsideAndKeepsOthers() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let registry = rig.registry
        try registry.register(udid: "IN", worktree: rig.worktree)
        try registry.register(udid: "SIB", worktree: rig.worktree + "2")
        try registry.register(udid: "OUT", worktree: "/elsewhere")
        let runner = SimctlRunner()
        let derived = rig.derived
        await rig.cleaner(runner, derivedData: { derived }).clean(worktree: rig.worktree)
        #expect(runner.simctlCalls == [["simctl", "delete", "IN"]])
        #expect(try registry.entries().map(\.udid).sorted() == ["OUT", "SIB"])
    }

    @Test func aFailedDeleteKeepsTheEntryAndInvalidDeviceDropsIt() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let registry = rig.registry
        try registry.register(udid: "FAIL", worktree: rig.worktree)
        try registry.register(udid: "GONE", worktree: rig.worktree + "/sub")
        try registry.register(udid: "OK", worktree: rig.worktree)
        let runner = SimctlRunner()
        runner.replies["FAIL"] = CommandResult(status: 164, stdout: "", stderr: "Unable to delete: busy")
        runner.replies["GONE"] = CommandResult(status: 164, stdout: "", stderr: "Invalid device: GONE")
        let derived = rig.derived
        await rig.cleaner(runner, derivedData: { derived }).clean(worktree: rig.worktree)
        #expect(runner.simctlCalls.count == 3)
        #expect(try registry.entries().map(\.udid) == ["FAIL"])
    }

    @Test func aRemovedWorktreeUnderASymlinkedParentStillMatches() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        // temp.url is canonical (/private/tmp/...); the stored path may come through the /tmp symlink.
        let canonical = rig.temp.url.path
        try #require(canonical.hasPrefix("/private/tmp/"))
        let viaSymlink = "/tmp/" + canonical.dropFirst("/private/tmp/".count) + "/wt"
        try rig.folder("match", workspace: rig.worktree + "/A.xcodeproj")
        try rig.registry.register(udid: "IN", worktree: rig.worktree)
        let runner = SimctlRunner()
        let derived = rig.derived
        await rig.cleaner(runner, derivedData: { derived }).clean(worktree: viaSymlink)
        #expect(!rig.exists("match"))
        #expect(runner.simctlCalls.count == 1)
    }

    @Test func aThrowingOrTimedOutSimctlKeepsTheEntryAndContinues() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let registry = rig.registry
        try registry.register(udid: "HANG", worktree: rig.worktree)
        try registry.register(udid: "OK", worktree: rig.worktree)
        let runner = SimctlRunner()
        runner.throwing = ["HANG"]
        let derived = rig.derived
        await rig.cleaner(runner, derivedData: { derived }).clean(worktree: rig.worktree)
        #expect(runner.simctlCalls.count == 2)
        #expect(try registry.entries().map(\.udid) == ["HANG"])
    }

    @Test func aFolderThatCantBeDeletedIsSkippedAndTheRestStillGo() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.folder("a-stuck", workspace: rig.worktree + "/A.xcodeproj")
        try rig.folder("b-fine", workspace: rig.worktree + "/B.xcodeproj")
        let stuck = rig.derived.appending(path: "a-stuck/locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stuck, withIntermediateDirectories: true)
        try "x".write(to: stuck.appending(path: "file"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stuck.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.path) }
        let derived = rig.derived
        await rig.cleaner(derivedData: { derived }).clean(worktree: rig.worktree)
        #expect(rig.exists("a-stuck"))
        #expect(!rig.exists("b-fine"))
    }

    @Test func hostileWorkspacePathsLeaveFoldersAlone() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.folder("empty", workspace: "")
        try rig.folder("root", workspace: "/")
        try rig.folder("dotdot", workspace: rig.worktree + "/../x")
        try rig.folder("relative", workspace: "wt/A.xcodeproj")
        let derived = rig.derived
        await rig.cleaner(derivedData: { derived }).clean(worktree: rig.worktree)
        for name in ["empty", "root", "dotdot", "relative"] { #expect(rig.exists(name), "\(name)") }
    }

    @Test func pathComponentPrefix() {
        #expect(WorktreeArtifactCleaner.path("/a/wt/x", isInside: "/a/wt", caseInsensitive: false))
        #expect(!WorktreeArtifactCleaner.path("/a/wt2", isInside: "/a/wt", caseInsensitive: false))
        #expect(WorktreeArtifactCleaner.path("/A/WT", isInside: "/a/wt", caseInsensitive: true))
        #expect(!WorktreeArtifactCleaner.path("/A/WT", isInside: "/a/wt", caseInsensitive: false))
    }
}
