import Foundation
import Testing
@testable import PercolatorCore

/// The one copy of a panel folder into a panels folder (#1430): whole or not at all, never over something, links as links.
@Suite(.timeLimit(.minutes(1))) struct PanelCopyTests {
    private struct Rig {
        let temp: TempDir
        let source: URL
        let root: URL

        init() throws {
            temp = try TempDir()
            source = temp.url.appending(path: "from/prs", directoryHint: .isDirectory)
            root = temp.url.appending(path: "panels", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: source.appending(path: "lib"), withIntermediateDirectories: true)
            try write("one", "panel.json")
            try write("two", "lib/a.js")
        }

        func write(_ text: String, _ path: String) throws { try Data(text.utf8).write(to: source.appending(path: path)) }
        func copy(replacing: Bool = false) throws(PanelCopy.Failure) { try PanelCopy.copy(source, to: root, name: "prs", replacing: replacing) }
        /// Hidden names too: a staged copy left behind shows here.
        var listed: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted() }
    }

    @Test func aCopyHoldsEveryEntryAndLeavesNothingElse() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rig.source.appending(path: "lib/a.js").path)
        // A link out of the folder is copied as a link, never what it points to.
        try FileManager.default.createSymbolicLink(atPath: rig.source.appending(path: "out").path, withDestinationPath: "/etc/hosts")
        try rig.copy()
        #expect(rig.listed == ["prs"])
        let copy = rig.root.appending(path: "prs", directoryHint: .isDirectory)
        #expect(try PanelFolderHash.hash(of: copy) == PanelFolderHash.hash(of: rig.source))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: copy.appending(path: "out").path) == "/etc/hosts")
    }

    @Test func anExistingEntryIsNeverReplacedUnlessAsked() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try FileManager.default.createDirectory(at: rig.root, withIntermediateDirectories: true)
        let taken = rig.root.appending(path: "prs", directoryHint: .notDirectory)
        // A dangling link has the name too.
        try FileManager.default.createSymbolicLink(atPath: taken.path, withDestinationPath: "/nowhere")
        #expect(throws: PanelCopy.Failure.exists) { try rig.copy() }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: taken.path) == "/nowhere")
        try rig.copy(replacing: true)
        #expect(PanelCatalog.isRealDirectory(taken) && rig.listed == ["prs"])
    }

    /// A mark names the copy, not its content; a copy without one drops the old one's.
    @Test func aMarkGoesOnTheCopyAloneAndMovesWithIt() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let copy = try PanelCopy.copy(rig.source, to: rig.root, name: "prs", mark: "one")
        #expect(PanelCopy.mark(of: copy) == "one" && PanelCopy.mark(of: rig.source) == nil)
        #expect(try PanelFolderHash.hash(of: copy) == PanelFolderHash.hash(of: rig.source))
        try PanelCopy.copy(rig.source, to: rig.root, name: "prs", replacing: true, mark: "two")
        #expect(PanelCopy.mark(of: copy) == "two" && rig.listed == ["prs"])
        let moved = rig.temp.url.appending(path: "moved", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: copy, to: moved)
        #expect(PanelCopy.mark(of: moved) == "two" && PanelCopy.mark(of: copy) == nil)
    }

    @Test func whatCannotBeCopiedLeavesNothingAndKeepsWhatWasThere() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.copy()
        let kept = try PanelFolderHash.hash(of: rig.root.appending(path: "prs"))
        #expect(mkfifo(rig.source.appending(path: "pipe").path, 0o600) == 0)
        #expect(throws: PanelCopy.Failure.unreadable) { try rig.copy(replacing: true) }
        try FileManager.default.removeItem(at: rig.source.appending(path: "pipe"))
        for index in 0...PanelFolderHash.maxEntries { try rig.write("", "f\(index)") }
        #expect(throws: PanelCopy.Failure.tooLarge) { try rig.copy(replacing: true) }
        #expect(rig.listed == ["prs"])
        #expect(try PanelFolderHash.hash(of: rig.root.appending(path: "prs")) == kept)

        let link = rig.temp.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: rig.source)
        #expect(throws: PanelCopy.Failure.unreadable) { try PanelCopy.copy(link, to: rig.root, name: "other") }
    }

    @Test func aPanelsFolderThatCannotBeWrittenIsAFailure() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try Data().write(to: rig.root)
        #expect { try rig.copy() } throws: { error in
            if case PanelCopy.Failure.failed = error { true } else { false }
        }
    }
}
