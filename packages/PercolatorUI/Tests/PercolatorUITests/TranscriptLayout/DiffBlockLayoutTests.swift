import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #851: a diff block's header (file, Copy, Open in Diff Pane), its optional line-number gutter and hunk rows.
@Suite(.timeLimit(.minutes(1))) struct DiffBlockLayoutTests {
    static func context(root: String? = nil) -> TranscriptLayoutContext {
        TranscriptLayoutContext(width: ToolRowLayoutTests.width, bodySize: TranscriptType.designBodySize, linkingFiles: false, diffRoot: root)
    }

    static func edit(_ path: String = "/r/p/a.swift") -> ToolRow {
        ToolRowLayoutTests.tool("Edit", input: .object(["file_path": .string(path), "old_string": .string("let a = 1"),
                                                        "new_string": .string("let a = 2")]), result: ToolRowLayoutTests.result("ok"))
    }

    static func fileChange(_ changes: [(String, String, String)]) -> ToolRow {
        let list: [JSONValue] = changes.map { .object(["path": .string($0.0), "kind": .string($0.1), "diff": .string($0.2)]) }
        return ToolRowLayoutTests.tool("fileChange", input: .object(["changes": .array(list)]))
    }

    static let patch = "@@ -12,3 +14,3 @@\n a\n-b\n+c\n d\n"

    static func decorations(_ row: RowLayout) -> [PieceLayout.Decoration] { row.pieces.flatMap(\.layout.decorations) }

    static func strings(_ row: RowLayout) -> [String] { ToolRowLayoutTests.texts(row) }

    @Test func theHeaderNamesTheFileRelativeToTheRootAndOffersCopy() throws {
        let row = try #require(ToolRowLayoutTests.layout(Self.edit(), context: Self.context(root: "/r/p")))
        #expect(Self.strings(row).contains("a.swift"))
        let copies = Self.decorations(row).compactMap { if case .copyCode(_, let code) = $0 { code } else { nil } }
        #expect(copies == ["-let a = 1\n+let a = 2"])
    }

    /// The file name's accessibility region stops short of Open and Copy: over them it would take their clicks and AX hits
    /// (XCUITest found Copy "not hittable").
    @Test func theFileNameRegionLeavesRoomForTheButtons() throws {
        let row = try #require(ToolRowLayoutTests.layout(Self.edit(), context: Self.context(root: "/r/p")))
        let region = try #require(row.regions.first { $0.text == "a.swift" })
        let header = try #require(row.pieces.first { $0.layout.decorations.contains { if case .copyCode = $0 { true } else { false } } })
        let buttons = header.layout.decorations.compactMap { decoration -> CGRect? in
            switch decoration {
            case .copyCode(let rect, _), .openDiff(let rect, _): rect.offsetBy(dx: header.origin.x, dy: header.origin.y)
            default: nil
            }
        }
        #expect(buttons.count == 2)
        #expect(buttons.allSatisfy { !$0.intersects(region.rect) })
    }

    @Test func aFileOutsideTheRootKeepsItsFullPath() throws {
        let row = try #require(ToolRowLayoutTests.layout(Self.edit("/other/a.swift"), context: Self.context(root: "/r/p")))
        #expect(Self.strings(row).contains("/other/a.swift"))
    }

    @Test func openInDiffPaneOnlyForAFileUnderTheRoot() throws {
        func opens(_ path: String, root: String?) throws -> [String] {
            let row = try #require(ToolRowLayoutTests.layout(Self.edit(path), context: Self.context(root: root)))
            return Self.decorations(row).compactMap { if case .openDiff(_, let path) = $0 { path } else { nil } }
        }
        #expect(try opens("/r/p/a.swift", root: "/r/p") == ["/r/p/a.swift"])
        #expect(try opens("/other/a.swift", root: "/r/p").isEmpty)
        #expect(try opens("/r/p/a.swift", root: nil).isEmpty, "no opener (iOS, no root): no button")
    }

    @Test func anEditHasNoLineNumberGutter() throws {
        let row = try #require(ToolRowLayoutTests.layout(Self.edit(), context: Self.context(root: "/r/p")))
        let lines = try #require(EditDiff.lines(for: Self.edit()))
        let diff = try #require(row.pieces.first { $0.layout.texts.count == 2 * lines.count && $0.origin.x == 0 })
        #expect(diff.layout.texts.count == 2 * lines.count)
    }

    @Test func hunkLinesGetOldAndNewNumbers() throws {
        let row = try #require(ToolRowLayoutTests.layout(Self.fileChange([("/r/p/a.swift", "update", Self.patch)]),
                                                         context: Self.context(root: "/r/p")))
        let strings = Self.strings(row)
        for number in ["12", "13", "14", "15", "16"] { #expect(strings.contains(number), "\(number)") }
    }

    @Test func voiceOverReadsALineWithoutItsNumbers() throws {
        let row = try #require(ToolRowLayoutTests.layout(Self.fileChange([("/r/p/a.swift", "update", Self.patch)]),
                                                         context: Self.context(root: "/r/p")))
        let region = try #require(row.regions.first { $0.text.contains("−") && $0.text.contains("+") })
        #expect(region.text == "  a\n− b\n+ c\n  d")
    }

    @Test func aSecondHunkShowsADimmedRangeRowWithoutNumbers() throws {
        let diff = "@@ -1 +1 @@\n-a\n+b\n@@ -9 +9 @@\n-c\n+d\n"
        let row = try #require(ToolRowLayoutTests.layout(Self.fileChange([("/r/a", "update", diff)]), context: Self.context()))
        let separator = try #require(row.pieces.flatMap(\.layout.texts).first { $0.layout.string.string == "@@ -9 +9 @@" })
        #expect(separator.layout.lines.flatMap(\.runs).allSatisfy { $0.role == .secondary })
    }

    @Test func eachChangedFileIsItsOwnBlock() throws {
        let row = try #require(ToolRowLayoutTests.layout(Self.fileChange([("/r/a", "update", Self.patch), ("/r/b", "add", "x\n")]),
                                                         context: Self.context(root: "/r")))
        let copies = Self.decorations(row).compactMap { if case .copyCode = $0 { 1 } else { nil } }
        #expect(copies.count == 2)
        #expect(Self.strings(row).contains("a") && Self.strings(row).contains("b"))
    }

    @Test func aChangeWithoutAnyLinesDrawsNoHeaderOnlyBlock() throws {
        let row = try #require(ToolRowLayoutTests.layout(Self.fileChange([("/r/a", "update", "")]), context: Self.context(root: "/r")))
        #expect(!Self.decorations(row).contains { if case .copyCode = $0 { true } else { false } })
    }
}
