import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #858: a closed Edit/Write row shows the first `ToolBodyMetrics.previewLineCount` lines of its diff under the title,
/// inset to the title's leading edge, with "N more lines" under it; clicking the preview expands the row.
@Suite(.timeLimit(.minutes(1))) struct EditPreviewLayoutTests {
    static let id = "u"
    static let insetX = ToolLine.tileSize + Double(Spacing.m)

    /// A Write of `lines` lines: `lines` added diff lines.
    static func write(lines: Int, error: Bool = false) -> ToolRow {
        let content = (0..<lines).map { "line \($0)" }.joined(separator: "\n")
        return ToolRowLayoutTests.tool("Write", input: .object(["file_path": .string("/a.txt"), "content": .string(content)]),
                                       result: ToolRowLayoutTests.result("ok", error: error))
    }

    static func layout(_ tool: ToolRow) throws -> RowLayout { try #require(ToolRowLayoutTests.layout(tool)) }

    /// The preview's diff piece: the one placed at the title's leading edge with the diff's gutter + text pairs.
    static func preview(_ row: RowLayout) -> RowLayout.PlacedPiece? {
        row.pieces.first { $0.origin.x == insetX && !$0.layout.texts.isEmpty && $0.layout.texts.count % 2 == 0 }
    }

    static func caption(_ row: RowLayout) -> RowLayout.PlacedPiece? {
        row.pieces.first { $0.origin.x == insetX && $0.layout.texts.count == 1 }
    }

    static let closed: Expansion = [id: false]
    static let open: Expansion = [id: true]

    @Test(arguments: [(3, 3, nil as String?), (8, 8, nil), (9, 8, "1 more line"), (20, 8, "12 more lines")])
    func previewShowsTheFirstEightLines(_ total: Int, _ shown: Int, _ more: String?) throws {
        let row = try Self.layout(Self.write(lines: total))
        let preview = try #require(Self.preview(row))
        #expect(preview.layout.texts.count == 2 * shown)
        let lines = try #require(EditDiff.lines(for: Self.write(lines: total)))
        let texts = stride(from: 1, to: preview.layout.texts.count, by: 2).map { preview.layout.texts[$0].layout.string.string }
        #expect(texts == lines.prefix(shown).map(\.text))
        #expect(Self.caption(row)?.layout.texts.first?.layout.string.string == more)
    }

    @Test func theClosedRowIsHeaderPlusPreviewAndCaption() throws {
        let row = try Self.layout(Self.write(lines: 20))
        let caption = try #require(Self.caption(row))
        let inset = TranscriptRowInsets.compact
        #expect(abs(row.height(Self.closed) - (caption.origin.y + caption.layout.height + inset)) < 0.01)
        let preview = try #require(Self.preview(row))
        #expect(preview.origin.y > inset, "under the header")
        #expect(caption.origin.y > preview.origin.y + preview.layout.height)
        let short = try Self.layout(Self.write(lines: 3))
        let shortPreview = try #require(Self.preview(short))
        #expect(abs(short.height(Self.closed) - (shortPreview.origin.y + shortPreview.layout.height + inset)) < 0.01)
    }

    @Test func expandedShowsTheFullDiffInsteadOfThePreview() throws {
        let row = try Self.layout(Self.write(lines: 20))
        let preview = try #require(Self.preview(row))
        let full = try #require(row.pieces.first { $0.origin.x == 0 && $0.layout.texts.count == 40 })
        let open = FoldGeometry(folds: row.folds, expansion: Self.open)
        let closed = FoldGeometry(folds: row.folds, expansion: Self.closed)
        #expect(open.hides(top: preview.origin.y, bottom: preview.origin.y + preview.layout.height))
        #expect(!open.hides(top: full.origin.y, bottom: full.origin.y + full.layout.height))
        #expect(!closed.hides(top: preview.origin.y, bottom: preview.origin.y + preview.layout.height))
        #expect(closed.hides(top: full.origin.y, bottom: full.origin.y + full.layout.height))
        #expect(abs(row.height(Self.open) - (row.height - open.removed)) < 0.01)
        #expect(open.removed > 0, "the preview's band leaves the expanded row")
    }

    @Test func clickingThePreviewTogglesTheRow() throws {
        let row = try Self.layout(Self.write(lines: 20))
        let preview = try #require(Self.preview(row))
        let caption = try #require(Self.caption(row))
        let fold = try #require(row.folds.first { $0.inverted })
        #expect(fold.key == Self.id)
        #expect(fold.toggle.contains(CGPoint(x: preview.origin.x + 5, y: preview.origin.y + preview.layout.height / 2)))
        #expect(fold.toggle.contains(CGPoint(x: caption.origin.x + 1, y: caption.origin.y + 1)))
        let region = try #require(row.regions.first { $0.id == "tool-preview-\(Self.id)" })
        #expect(region.kind == .toggle && region.key == Self.id)
        let keys = row.expansionKeys.map(\.key)
        #expect(Set(keys).count == keys.count, "one entry per key")
    }

    @Test func theBorderFollowsThePreview() throws {
        let row = try Self.layout(Self.write(lines: 3))
        let preview = try #require(Self.preview(row))
        #expect(row.backdrops.contains(.init(rect: CGRect(x: Self.insetX, y: preview.origin.y,
                                                          width: ToolRowLayoutTests.width - Self.insetX, height: preview.layout.height),
                                             radius: ToolLayout.cornerRadius, kind: .border(.quaternary))))
    }

    @Test func aFailedEditStillPreviews() throws {
        #expect(try Self.preview(Self.layout(Self.write(lines: 3, error: true))) != nil)
    }

    @Test func noDiffNoPreview() throws {
        let empty = try Self.layout(Self.write(lines: 0))
        #expect(Self.preview(empty) == nil && !empty.folds.contains { $0.inverted })
        let malformed = try Self.layout(ToolRowLayoutTests.tool("Edit", input: .object(["file_path": .string("/a")])))
        #expect(!malformed.folds.contains { $0.inverted })
        let bash = try Self.layout(ToolRowLayoutTests.tool(result: ToolRowLayoutTests.result("x")))
        #expect(!bash.folds.contains { $0.inverted })
    }
}
