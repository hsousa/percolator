import Foundation
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct SimRegistryTests {
    let root = TempRoot()
    var sims: SimRegistry { SlotStore(root: root.url).sims }
    var file: URL { root.url.appending(path: "sims.json") }

    @Test func registerAndList() throws {
        #expect(try sims.entries().isEmpty)
        try sims.register(udid: "A", worktree: "/r/a")
        try sims.register(udid: "B", worktree: "/r/b")
        let entries = try sims.entries()
        #expect(entries.map(\.udid) == ["A", "B"])
        #expect(entries.map(\.worktree) == ["/r/a", "/r/b"])
        #expect(entries.allSatisfy { abs($0.registeredAt.timeIntervalSinceNow) < 60 })
        // On-disk format: an array of {udid, worktree, registeredAt}.
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]]
        #expect(raw?.first?["udid"] as? String == "A")
        #expect(raw?.first?["registeredAt"] is String)
    }

    @Test func reRegisterReplaces() throws {
        try sims.register(udid: "A", worktree: "/r/a")
        try sims.register(udid: "B", worktree: "/r/b")
        try sims.register(udid: "A", worktree: "/r/c")
        #expect(try sims.entries().map(\.udid).sorted() == ["A", "B"])
        #expect(try sims.entries().first { $0.udid == "A" }?.worktree == "/r/c")
    }

    @Test func entriesInsideUsesPathPrefix() throws {
        try sims.register(udid: "exact", worktree: "/a/wt")
        try sims.register(udid: "inner", worktree: "/a/wt/sub")
        try sims.register(udid: "sibling", worktree: "/a/wt2")
        #expect(try sims.entries(inside: "/a/wt").map(\.udid).sorted() == ["exact", "inner"])
        #expect(try sims.entries(inside: "/a/wt/").map(\.udid).sorted() == ["exact", "inner"])
        #expect(try sims.entries(inside: "/b").isEmpty)
    }

    @Test func remove() throws {
        try sims.register(udid: "A", worktree: "/r/a")
        try sims.register(udid: "B", worktree: "/r/b")
        try sims.register(udid: "C", worktree: "/r/c")
        try sims.remove(udids: ["A", "C", "missing"])
        #expect(try sims.entries().map(\.udid) == ["B"])
        try sims.remove(udids: [])
        #expect(try sims.entries().map(\.udid) == ["B"])
    }

    @Test func concurrentRegistersKeepEveryEntry() async throws {
        let sims = self.sims
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<30 {
                group.addTask { try sims.register(udid: "U\(index)", worktree: "/r/\(index)") }
            }
            try await group.waitForAll()
        }
        #expect(try Set(sims.entries().map(\.udid)) == Set((0..<30).map { "U\($0)" }))
    }

    @Test(arguments: [Data("not json".utf8), Data(#"{"udid":"x"}"#.utf8), Data(#"[{"udid":1}]"#.utf8), Data(repeating: 0x5B, count: 5_000_000)])
    func corruptFileTreatedEmptyAndRewritten(contents: Data) throws {
        try contents.write(to: file)
        #expect(try sims.entries().isEmpty)
        try sims.register(udid: "A", worktree: "/r/a")
        #expect(try sims.entries().map(\.udid) == ["A"])
    }

    @Test func badEntriesDroppedGoodKept() throws {
        let json = #"[{"udid":"A","worktree":"/r/a","registeredAt":"2026-01-01T00:00:00Z"},{"udid":5},{"udid":"B","worktree":"/r/b","registeredAt":"2026-01-01T00:00:00.5Z","extra":true}]"#
        try Data(json.utf8).write(to: file)
        #expect(try sims.entries().map(\.udid) == ["A", "B"])
    }

    @Test func anOldEntryHasNoNameOrLastUse() throws {
        try Data(#"[{"udid":"A","worktree":"/r/a","registeredAt":"2026-01-01T00:00:00Z"}]"#.utf8).write(to: file)
        let entry = try #require(try sims.entries().first)
        #expect(entry.name == nil && entry.lastUsed == nil && entry.runtimeMissing == nil)
    }

    /// #1030: only `markRuntimeMissing` sets it; a use or a registration clears it.
    @Test func aMissingRuntimeMarkIsClearedByAUseOrARegistration() throws {
        for udid in ["A", "B", "C"] { try sims.register(udid: udid, worktree: "/r/a", name: "n") }
        try sims.markRuntimeMissing(udids: ["A", "B", "OTHER"])
        try sims.markRuntimeMissing(udids: [])
        #expect(try sims.entries().map(\.runtimeMissing) == [true, true, nil])
        try sims.touch(udid: "A", name: "n")
        try sims.register(udid: "B", worktree: "/r/a")
        #expect(try sims.entries().allSatisfy { $0.runtimeMissing == nil })
        #expect(try sims.entries().count == 3)
    }

    @Test func registerAndTouchRoundTripNameAndLastUse() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try sims.register(udid: "A", worktree: "/r/a", name: "ptr-a-iPhone", now: start)
        #expect(try sims.entries().first?.name == "ptr-a-iPhone")
        #expect(try sims.entries().first?.lastUsed == start)
        try sims.touch(udid: "A", name: "ptr-a-iPhone", now: start + 60)
        let touched = try #require(try sims.entries().first)
        #expect(touched.lastUsed == start + 60 && touched.registeredAt == start)
    }

    /// The cut-over import (ADR 0030): entries kept as they were (dates, names, flags); a udid already there wins.
    @Test func importingAddsOnlyUnknownUdidsAsTheyWere() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try sims.register(udid: "A", worktree: "/r/mine", name: "mine", now: start)
        var old = SimRegistry.Entry(udid: "B", worktree: "/r/b", registeredAt: start - 60, name: "ptr-b", lastUsed: start - 30)
        old.runtimeMissing = true
        let clash = SimRegistry.Entry(udid: "A", worktree: "/r/theirs", registeredAt: start - 90, name: "theirs")
        #expect(try sims.importing([old, clash]) == 1)
        #expect(try sims.entries() == [
            SimRegistry.Entry(udid: "A", worktree: "/r/mine", registeredAt: start, name: "mine", lastUsed: start), old,
        ])
        #expect(try sims.importing([old]) == 0)
        #expect(try sims.entries().count == 2)
    }

    @Test func touchFillsAMissingNameAndNeverRegisters() throws {
        try sims.register(udid: "A", worktree: "/r/a")
        try sims.touch(udid: "A", name: "ptr-a-iPhone")
        try sims.touch(udid: "OTHER", name: "n")
        #expect(try sims.entries().map(\.udid) == ["A"])
        #expect(try sims.entries().first?.name == "ptr-a-iPhone")
    }

    /// `sim register` (no name) on a private simulator keeps the name its fast path finds it by.
    @Test func reRegisterWithoutANameKeepsIt() throws {
        try sims.register(udid: "A", worktree: "/r/a", name: "ptr-a-iPhone")
        try sims.register(udid: "A", worktree: "/r/a")
        #expect(try sims.entries().first?.name == "ptr-a-iPhone")
    }

    @Test func aWorktreeOnAnUnmountedVolumeIsNotGone() {
        let dirs: Set<String> = ["/r/here", "/Volumes/Mounted"]
        let isDirectory = { dirs.contains($0) }
        #expect(!SimRegistry.worktreeIsGone("/r/here", isDirectory: isDirectory))
        #expect(SimRegistry.worktreeIsGone("/r/removed", isDirectory: isDirectory))
        #expect(SimRegistry.worktreeIsGone("", isDirectory: isDirectory))
        #expect(SimRegistry.worktreeIsGone("/Volumes/Mounted/wt", isDirectory: isDirectory))
        #expect(!SimRegistry.worktreeIsGone("/Volumes/Unplugged/wt", isDirectory: isDirectory))
        #expect(!SimRegistry.worktreeIsGone("/Volumes/Unplugged/a/../wt", isDirectory: isDirectory))
    }

    @Test func onlyAMissingPathIsNotMaybeADirectory() throws {
        let fm = FileManager.default
        let dir = root.url.appending(path: "wt", directoryHint: .isDirectory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = root.url.appending(path: "file")
        try Data().write(to: file)
        #expect(SimRegistry.mayBeDirectory(dir.path))
        #expect(!SimRegistry.mayBeDirectory(root.url.appending(path: "missing").path))
        #expect(!SimRegistry.mayBeDirectory(file.path))
        #expect(!SimRegistry.mayBeDirectory(file.path + "/below"), "ENOTDIR is gone")
        #expect(!SimRegistry.mayBeDirectory(""))
        // No permission to look (a TCC-protected or locked folder): unknown, never gone.
        let locked = root.url.appending(path: "locked", directoryHint: .isDirectory)
        try fm.createDirectory(at: locked.appending(path: "wt"), withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(SimRegistry.mayBeDirectory(locked.path + "/wt"))
        #expect(!SimRegistry.worktreeIsGone(locked.path + "/wt", isDirectory: SimRegistry.mayBeDirectory))
    }
}
