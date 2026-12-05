import Foundation
@testable import Slots
import SlotsClient
import Testing

/// `derived-data.json` and `derived-data delete` (#1221): what is recorded, what is deleted, and what is never touched.
@Suite(.timeLimit(.minutes(1))) struct DerivedDataTests {
    let temp = TempRoot()
    var store: URL { temp.url.appending(path: "store") }
    var registry: DerivedDataRegistry { DerivedDataRegistry(root: store) }
    /// Under `/var/folders` (a symlink to `/private/var`): Xcode's `WorkspacePath` and the canonical checkout differ.
    var derivedRoot: URL { temp.url.appending(path: "DerivedData") }
    var context: DerivedDataAPI.Context { DerivedDataAPI.Context(registry: registry, derivedDataRoot: derivedRoot.path) }

    func canonical(_ url: URL) -> String { SimAPI.canonical(url.path) }

    /// A checkout folder (with `.git`) under the temp root.
    func checkout(_ name: String) throws -> URL {
        let url = temp.url.appending(path: name)
        try FileManager.default.createDirectory(at: url.appending(path: ".git"), withIntermediateDirectories: true)
        return url
    }

    /// `<root>/<name>` with an `info.plist` naming `workspace` (nil = no plist).
    @discardableResult
    func derived(_ name: String, workspace: String?, in root: URL? = nil) throws -> URL {
        let folder = (root ?? derivedRoot).appending(path: name)
        try FileManager.default.createDirectory(at: folder.appending(path: "Build"), withIntermediateDirectories: true)
        if let workspace {
            let plist = try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": workspace], format: .xml, options: 0)
            try plist.write(to: folder.appending(path: "info.plist"))
        }
        return folder
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    // MARK: registry

    @Test func recordReplacesByFolderAndRemoves() throws {
        try registry.record(folder: "/dd/A-x", checkout: "/c/a")
        try registry.record(folder: "/dd/B-y", checkout: "/c/b")
        try registry.record(folder: "/dd/A-x", checkout: "/c/a2")
        #expect(registry.entries().map(\.folder) == ["/dd/B-y", "/dd/A-x"])
        #expect(registry.entries().last?.checkout == "/c/a2")
        try registry.remove(registry.entries().filter { $0.folder == "/dd/B-y" })
        #expect(registry.entries().map(\.folder) == ["/dd/A-x"])
    }

    /// A sweep removes only the entries it read: a build recording the folder again meanwhile (a checkout recreated at the
    /// same path) keeps its entry.
    @Test func aFolderRecordedAgainDuringASweepKeepsItsEntry() throws {
        try registry.record(folder: "/dd/A-x", checkout: "/c/a", now: Date(timeIntervalSince1970: 1))
        let read = registry.entries()
        try registry.record(folder: "/dd/A-x", checkout: "/c/a", now: Date(timeIntervalSince1970: 2))
        #expect(registry.entries().map(\.recordedAt) == [Date(timeIntervalSince1970: 2)])
        try registry.remove(read)
        #expect(registry.entries().map(\.recordedAt) == [Date(timeIntervalSince1970: 2)])
        try registry.remove(registry.entries())
        #expect(registry.entries().isEmpty)
        try registry.record(folder: "", checkout: "/c/a")
        try registry.record(folder: "/dd/B", checkout: "")
        #expect(registry.entries().isEmpty)
    }

    @Test func corruptOrNewerEntriesReadLeniently() throws {
        let file = store.appending(path: "derived-data.json")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try Data(#"[{"folder":"/dd/A","checkout":"/c/a","recordedAt":"2026-01-01T00:00:00Z","future":1},{"folder":7},"x"]"#.utf8)
            .write(to: file)
        #expect(registry.entries().map(\.folder) == ["/dd/A"])
        try Data("not json".utf8).write(to: file)
        #expect(registry.entries().isEmpty)
        try registry.record(folder: "/dd/B", checkout: "/c/b")
        #expect(registry.entries().map(\.folder) == ["/dd/B"], "the next write replaces a corrupt file")
    }

    // MARK: record

    @Test func recordsOnlyFoldersXcodeNamesUnderTheRoot() {
        let checkout = "/c/a"
        DerivedDataAPI.record(.xcode(derivedData: derivedRoot.path + "/App-abc", products: nil), checkout: checkout, context: context)
        DerivedDataAPI.record(.xcode(derivedData: temp.url.path + "/custom", products: nil), checkout: checkout, context: context)
        DerivedDataAPI.record(.xcode(derivedData: derivedRoot.path + "/App-abc/nested", products: nil), checkout: checkout, context: context)
        DerivedDataAPI.record(.swiftPM(scratch: derivedRoot.path + "/pkg"), checkout: checkout, context: context)
        DerivedDataAPI.record(.folder(derivedRoot.path + "/Env-x"), checkout: checkout, context: context)
        DerivedDataAPI.record(nil, checkout: checkout, context: context)
        #expect(registry.entries().map(\.folder) == [derivedRoot.path + "/App-abc"])
        #expect(registry.entries().map(\.checkout) == [checkout])
    }

    // MARK: delete --inside

    @Test func insideDeletesFoldersWhoseWorkspaceIsInsideByWholeComponents() throws {
        let wt = try checkout("wt")
        // Xcode's path through the `/var` symlink; the target through realpath.
        let mine = try derived("App-a", workspace: wt.path + "/App.xcodeproj")
        let nested = try derived("Sub-b", workspace: wt.path + "/sub/Sub.xcworkspace")
        let sibling = try derived("App-c", workspace: temp.url.path + "/wt2/App.xcodeproj")
        let noPlist = try derived("Bare-d", workspace: nil)
        let relative = try derived("Rel-e", workspace: "wt/App.xcodeproj")
        try FileManager.default.removeItem(at: wt)
        let changes = DerivedDataAPI.delete(.inside(wt.path), context: context)
        #expect(Set(changes.deleted) == [mine.path, nested.path])
        #expect(changes.failed.isEmpty)
        #expect(!exists(mine) && !exists(nested))
        #expect(exists(sibling) && exists(noPlist) && exists(relative))
    }

    @Test func insideAlsoDeletesRegisteredFoldersOutsideTheRootAndDropsTheirEntries() throws {
        let wt = try checkout("wt")
        let otherRoot = temp.url.appending(path: "OldDerivedData")
        let moved = try derived("App-a", workspace: wt.path + "/App.xcodeproj", in: otherRoot)
        let foreign = try derived("Other-b", workspace: temp.url.path + "/other/O.xcodeproj", in: otherRoot)
        try registry.record(folder: moved.path, checkout: canonical(wt))
        try registry.record(folder: foreign.path, checkout: canonical(wt))
        try registry.record(folder: "/dd/elsewhere", checkout: "/c/live")
        let changes = DerivedDataAPI.delete(.inside(wt.path), context: context)
        #expect(changes.deleted == [moved.path])
        #expect(!exists(moved))
        #expect(exists(foreign), "a folder whose workspace isn't in the checkout is never deleted")
        #expect(registry.entries().map(\.folder) == ["/dd/elsewhere"])
    }

    @Test func insideWithoutADerivedDataRootDeletesNothing() {
        let changes = DerivedDataAPI.delete(.inside(temp.url.path + "/wt"), context: context)
        #expect(changes == SlotsDerivedDataChanges())
    }

    // MARK: delete --gone

    @Test func goneDeletesRegisteredFoldersOfDeletedCheckouts() throws {
        let gone = try checkout("gone")
        let live = try checkout("live")
        let goneFolder = try derived("App-a", workspace: gone.path + "/App.xcodeproj")
        // A live checkout whose generated project was wiped keeps its DerivedData.
        let liveFolder = try derived("Gen-b", workspace: live.path + "/Gen/Gen.xcodeproj")
        // Not registered: never deleted by --gone, even though its workspace is gone.
        let unregistered = try derived("Old-c", workspace: temp.url.path + "/vanished/Old.xcodeproj")
        try registry.record(folder: goneFolder.path, checkout: canonical(gone))
        try registry.record(folder: liveFolder.path, checkout: canonical(live))
        try FileManager.default.removeItem(at: gone)
        let changes = DerivedDataAPI.delete(.gone, context: context)
        #expect(changes.deleted == [goneFolder.path])
        #expect(!exists(goneFolder))
        #expect(exists(liveFolder) && exists(unregistered))
        #expect(registry.entries().map(\.folder) == [liveFolder.path])
    }

    @Test func goneKeepsCheckoutsOnUnmountedVolumesAndUnreadablePaths() throws {
        let folder = try derived("App-a", workspace: "/Volumes/NoSuchDisk-1221/wt/App.xcodeproj")
        try registry.record(folder: folder.path, checkout: "/Volumes/NoSuchDisk-1221/wt")
        #expect(DerivedDataAPI.delete(.gone, context: context) == SlotsDerivedDataChanges())
        #expect(exists(folder))

        let hidden = try derived("Hidden-b", workspace: temp.url.path + "/hidden/App.xcodeproj")
        try registry.record(folder: hidden.path, checkout: temp.url.path + "/hidden")
        var unreadable = context
        unreadable.mayBeDirectory = { _ in true }
        #expect(DerivedDataAPI.delete(.gone, context: unreadable) == SlotsDerivedDataChanges())
        #expect(exists(hidden))
        #expect(registry.entries().count == 2)
    }

    @Test func goneDropsEntriesItNeedNotDeleteAndKeepsUnprovenOnes() throws {
        let gone = try checkout("gone")
        // Reused for another workspace since (or never ours): left alone, entry dropped.
        let reused = try derived("App-a", workspace: temp.url.path + "/other/App.xcodeproj")
        // No readable plist (yet): left alone, entry kept for a later pass.
        let noPlist = try derived("Bare-b", workspace: nil)
        try registry.record(folder: reused.path, checkout: canonical(gone))
        try registry.record(folder: noPlist.path, checkout: canonical(gone))
        // Already deleted (Xcode, by hand).
        try registry.record(folder: derivedRoot.path + "/Missing-c", checkout: canonical(gone))
        try FileManager.default.removeItem(at: gone)
        #expect(DerivedDataAPI.delete(.gone, context: context) == SlotsDerivedDataChanges())
        #expect(exists(reused) && exists(noPlist))
        #expect(registry.entries().map(\.folder) == [noPlist.path])
        // Once Xcode wrote it, the next pass reclaims it.
        try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": gone.path + "/App.xcodeproj"], format: .xml, options: 0)
            .write(to: noPlist.appending(path: "info.plist"))
        #expect(DerivedDataAPI.delete(.gone, context: context).deleted == [noPlist.path])
        #expect(registry.entries().isEmpty)
    }

    @Test func aFolderThatCannotBeDeletedIsReportedAndKeepsItsEntry() throws {
        let gone = try checkout("gone")
        let folder = try derived("App-a", workspace: gone.path + "/App.xcodeproj")
        try registry.record(folder: folder.path, checkout: canonical(gone))
        try FileManager.default.removeItem(at: gone)
        // A read-only DerivedData root: its children can't be unlinked.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: derivedRoot.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: derivedRoot.path) }
        let changes = DerivedDataAPI.delete(.gone, context: context)
        #expect(changes.deleted.isEmpty)
        #expect(changes.failed.map(\.folder) == [folder.path])
        #expect(changes.failed.first?.message.isEmpty == false)
        #expect(registry.entries().map(\.folder) == [folder.path])
    }
}
