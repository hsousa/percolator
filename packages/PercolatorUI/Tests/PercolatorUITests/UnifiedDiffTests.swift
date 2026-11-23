import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct UnifiedDiffTests {
    static let patch = "--- a/f.swift\n+++ b/f.swift\n@@ -12,3 +14,3 @@ func x\n a\n-b\n+c\n d\n"

    @Test func numbersLinesFromTheHunkHeader() {
        #expect(UnifiedDiff.parse(Self.patch) == [
            DiffLine(kind: .context, text: "a", oldNumber: 12, newNumber: 14),
            DiffLine(kind: .removed, text: "b", oldNumber: 13),
            DiffLine(kind: .added, text: "c", newNumber: 15),
            DiffLine(kind: .context, text: "d", oldNumber: 14, newNumber: 16),
        ])
    }

    @Test func aMissingCountMeansOneLine() {
        #expect(UnifiedDiff.parse("@@ -5 +7 @@\n-x\n+y\n").map(\.oldNumber) == [5, nil])
    }

    @Test func aSecondHunkGetsADimmedSeparatorWithItsHeader() {
        let lines = UnifiedDiff.parse("@@ -1 +1 @@\n-a\n+b\n@@ -9 +9 @@\n-c\n+d\n")
        #expect(lines.map(\.kind) == [.removed, .added, .hunk, .removed, .added])
        #expect(lines[2] == DiffLine(kind: .hunk, text: "@@ -9 +9 @@"))
        #expect(lines[3].oldNumber == 9)
    }

    @Test func noNewlineMarkerIsUnnumberedAndNotCounted() {
        let lines = UnifiedDiff.parse("@@ -1,2 +1,2 @@\n a\n-b\n\\ No newline at end of file\n+c\n\\ No newline at end of file\n")
        #expect(lines.map(\.kind) == [.context, .removed, .note, .added, .note])
        #expect(lines[2] == DiffLine(kind: .note, text: "\\ No newline at end of file"))
        #expect(lines[3].newNumber == 2)
    }

    @Test func splitsAtLFCRLFAndLoneCROnly() {
        let lines = UnifiedDiff.parse("@@ -1,4 +1,4 @@\r\n a\r\n-b\r+c\n d\u{0C}e\u{0B}f\u{85}g\u{2028}h\n")
        #expect(lines.map(\.text) == ["a", "b", "c", "d\u{0C}e\u{0B}f\u{85}g\u{2028}h"])
    }

    @Test func emptyOrHunklessTextIsNoLines() {
        #expect(UnifiedDiff.parse("").isEmpty)
        #expect(UnifiedDiff.parse("--- a/f\n+++ b/f\n").isEmpty)
        #expect(UnifiedDiff.parse("@@ garbage @@\n+x\n").isEmpty)
    }

    // MARK: Blocks

    static func tool(_ name: String, _ input: [String: JSONValue]) -> ToolRow {
        ToolRow(id: "t", name: name, input: .object(input), result: nil, children: [])
    }

    @Test func anEditIsOneBlockWithItsFileAndNoNumbers() throws {
        let blocks = UnifiedDiff.blocks(for: Self.tool("Edit", ["file_path": .string("/r/a.swift"), "old_string": .string("a"), "new_string": .string("b")]))
        try #require(blocks.count == 1)
        #expect(blocks[0].path == "/r/a.swift")
        #expect(blocks[0].lines == EditDiff.lines(old: "a", new: "b"))
        #expect(!blocks[0].hasNumbers)
    }

    @Test func aMultiEditStaysOneBlock() {
        let edits: JSONValue = .array([.object(["old_string": .string("a"), "new_string": .string("b")]),
                                       .object(["old_string": .string("c"), "new_string": .string("d")])])
        #expect(UnifiedDiff.blocks(for: Self.tool("MultiEdit", ["file_path": .string("/r/a"), "edits": edits])).count == 1)
    }

    @Test func aCodexFileChangeIsOneBlockPerFileWithHunkNumbers() throws {
        let changes: JSONValue = .array([
            .object(["path": .string("/r/a.swift"), "kind": .string("update"), "diff": .string("@@ -3 +3 @@\n-x\n+y\n")]),
            .object(["path": .string("/r/b.swift"), "kind": .string("add"), "diff": .string("one\ntwo\n")]),
            .object(["path": .string("/r/c.swift"), "kind": .string("delete"), "diff": .string("gone\n")]),
        ])
        let blocks = UnifiedDiff.blocks(for: Self.tool("fileChange", ["changes": changes]))
        try #require(blocks.count == 3)
        #expect(blocks.map(\.path) == ["/r/a.swift", "/r/b.swift", "/r/c.swift"])
        #expect(blocks[0].hasNumbers)
        #expect(blocks[1].lines.map(\.kind) == [.added, .added])
        #expect(blocks[2].lines.map(\.kind) == [.removed])
        #expect(!blocks[1].hasNumbers)
    }

    @Test func aChangeWithoutAnyDiffDrawsNoHeaderOnlyBlock() {
        let changes: JSONValue = .array([.object(["path": .string("/r/a"), "kind": .string("update"), "diff": .string("")])])
        #expect(UnifiedDiff.blocks(for: Self.tool("fileChange", ["changes": changes])).isEmpty)
        #expect(UnifiedDiff.blocks(for: Self.tool("Edit", ["file_path": .string("/r/a"), "old_string": .string(""), "new_string": .string("")])).isEmpty)
        #expect(UnifiedDiff.blocks(for: Self.tool("Bash", [:])).isEmpty)
    }

    // MARK: Header, Copy, Open

    @Test func copyIsUnifiedText() {
        let block = DiffBlock(path: "/r/a", lines: UnifiedDiff.parse("@@ -1 +1 @@\n-a\n+b\n@@ -9 +9 @@\n c\n\\ No newline at end of file\n"))
        #expect(block.copyText == "-a\n+b\n@@ -9 +9 @@\n c\n\\ No newline at end of file")
        #expect(DiffBlock(path: nil, lines: [DiffLine(kind: .removed, text: "x"), DiffLine(kind: .added, text: "y")]).copyText == "-x\n+y")
    }

    @Test func theHeaderPathIsRelativeToTheRootOnlyWhenUnderIt() {
        let inside = DiffBlock(path: "/r/p/a.swift", lines: [])
        #expect(inside.displayPath(root: "/r/p") == "a.swift")
        #expect(inside.displayPath(root: "/r/p/") == "a.swift")
        #expect(inside.isUnder(root: "/r/p"))
        let sibling = DiffBlock(path: "/r/p2/a.swift", lines: [])
        #expect(sibling.displayPath(root: "/r/p") == "/r/p2/a.swift")
        #expect(!sibling.isUnder(root: "/r/p"))
        #expect(!inside.isUnder(root: nil))
        #expect(!DiffBlock(path: nil, lines: []).isUnder(root: "/r/p"))
        #expect(DiffBlock(path: "/r/p/../q/a", lines: []).displayPath(root: "/r/p") == "/r/q/a")
    }

    /// `/tmp`, `/var` and `/etc` are the same folders as `/private/tmp`...: a project stored by its realpath still holds a
    /// file an agent names the short way, and the other way round.
    @Test func thePrivateFirmlinkPrefixIsTheSameFolder() {
        #expect(DiffBlock(path: "/tmp/p/a.swift", lines: []).displayPath(root: "/private/tmp/p") == "a.swift")
        #expect(DiffBlock(path: "/private/var/p/a.swift", lines: []).displayPath(root: "/var/p") == "a.swift")
        #expect(DiffBlock(path: "/tmp/p/a.swift", lines: []).isUnder(root: "/private/tmp/p"))
        #expect(!DiffBlock(path: "/private/other/a.swift", lines: []).isUnder(root: "/other"), "only the three firmlinks")
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct DiffOpenerTests {
    /// #851: the host hands the surface its opener through the environment; its root is what the layout reads.
    @Test func theEnvironmentCarriesTheHostsOpenerAndItsRoot() {
        var values = EnvironmentValues()
        #expect(values.diffOpener == nil)
        var opened: [String] = []
        values.diffOpener = DiffOpener(root: "/r/p") { opened.append($0) }
        #expect(values.diffOpener?.root == "/r/p")
        values.diffOpener?.open("a.swift")
        #expect(opened == ["a.swift"])
    }
}
