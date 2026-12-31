#if os(macOS)
import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #983: the shared painter draws a row exactly as the Mac cell does (same pixels), so an iOS host painting through it
/// draws what the Mac draws.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptRowPainterTests {
    typealias Layouts = ToolRowLayoutTests

    static let width = 760.0
    static let scale = 2.0
    static let context = TranscriptLayoutContext(width: TranscriptColumn.contentWidth(forColumn: width),
                                                 bodySize: TranscriptType.defaultBodySize, linkingFiles: false)

    static let prose = TranscriptRow.text(
        id: "p", text: "# Heading\n\nSome **bold** and `code` text with a [link](https://example.com).\n\n"
            + "> quoted line\n> and another\n\n- item one\n- item two\n\n---\n\n~~gone~~ End.",
        isStreaming: false)
    static let code = TranscriptRow.text(id: "c", text: "Code:\n\n```swift\nlet a = \"text\" // note\nfunc f() -> Int { 1 }\n```",
                                         isStreaming: false)
    static let edit = TranscriptRow.tool(Layouts.tool(
        "Edit", id: "e", input: .object(["file_path": .string("/a.swift"), "old_string": .string("let a = 1"),
                                          "new_string": .string("let a = 2")]),
        result: Layouts.result("ok", id: "e")))
    static let bash = TranscriptRow.tool(Layouts.tool(id: "u", result: Layouts.result(
        (1 ... 60).map { "line \($0)" }.joined(separator: "\n"), id: "u")))

    static let todos = TranscriptRow.todos(TodoCard(items: TodoCardLayoutTests.open, isLive: false))

    /// Each case: a row and whether its folds are open.
    nonisolated static let names = ["prose", "code", "edit-closed", "edit-open", "bash-open", "todos-open", "todos-closed"]
    static let cases: [(name: String, row: TranscriptRow, open: Bool)] = [
        ("prose", prose, false), ("code", code, false), ("edit-closed", edit, false), ("edit-open", edit, true),
        ("bash-open", bash, true), ("todos-open", todos, true), ("todos-closed", todos, false),
    ]

    static func layout(_ row: TranscriptRow) -> RowLayout {
        TranscriptLayoutBuilder.layout(row, version: 1, context: context, pieces: TranscriptPieceCache(),
                                       markdown: MarkdownBlockCache(countLimit: 50))
    }

    static func cell(_ layout: RowLayout, open: Bool) -> TranscriptDrawnCell {
        let expansion = layout.expansion { _, _ in open }
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        cell.appearance = NSAppearance(named: .aqua)
        cell.show(layout, expansion: expansion)
        cell.setFrameSize(NSSize(width: width, height: layout.height(expansion)))
        return cell
    }

    /// RGBA bytes of `draw` into a flipped bitmap the size of `size` at `scale`, as AppKit draws a flipped view, in
    /// the light appearance.
    static func render(_ size: CGSize, _ draw: (CGContext) -> Void) throws -> Data {
        let pixelsWide = Int(size.width * scale), pixelsHigh = Int(size.height * scale)
        let context = try #require(CGContext(
            data: nil, width: pixelsWide, height: pixelsHigh, bitsPerComponent: 8, bytesPerRow: pixelsWide * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.current = previous }
        try #require(NSAppearance(named: .aqua)).performAsCurrentDrawingAppearance { draw(context) }
        let image = try #require(context.makeImage())
        let data = try #require(image.dataProvider?.data as Data?)
        return data
    }

    static func cellPixels(_ cell: TranscriptDrawnCell) throws -> Data {
        try render(cell.bounds.size) { _ in cell.draw(cell.bounds) }
    }

    /// The painter alone, given the cell's shown state, draws the cell's pixels: what another host paints through it is
    /// what the Mac draws.
    @Test(arguments: names) func thePainterDrawsTheCellsPixels(_ name: String) throws {
        let entry = try #require(Self.cases.first { $0.name == name })
        let cell = Self.cell(Self.layout(entry.row), open: entry.open)
        let row = try #require(cell.paintedRow)
        let painted = try Self.render(cell.bounds.size) { context in
            TranscriptRowPainter.paint(row, dirty: cell.bounds, passes: StreamingReveal().passes(at: .zero), palette: .appKit(),
                                       symbols: AppKitTranscriptSymbols(), in: context)
        }
        let drawn = try Self.cellPixels(cell)
        #expect(drawn.contains { $0 != 0 }, "the cell drew something")
        #expect(painted == drawn, "\(name): painter and cell differ")
    }

    /// A shown piece follows the drawn state: an expanded-only piece only while open, a folded-away one never.
    @Test func whatIsShownFollowsTheExpansion() throws {
        let layout = Self.layout(Self.bash)
        let open = layout.expansion { _, _ in true }, closed = layout.expansion { _, _ in false }
        let shownOpen = layout.pieces.filter { TranscriptRowPainter.isShown($0, in: layout, expansion: open) }.count
        let shownClosed = layout.pieces.filter { TranscriptRowPainter.isShown($0, in: layout, expansion: closed) }.count
        #expect(shownOpen > shownClosed, "open \(shownOpen), closed \(shownClosed)")
    }

    /// A diff's fill, square header and line washes stay inside its rounded border: nothing paints past a corner.
    @Test func aDiffsFillsStayInsideItsRoundedCorners() throws {
        let write = TranscriptRow.tool(Layouts.tool(
            "Write", id: "w", input: .object(["file_path": .string("/a.swift"), "content": .string("let a = 1\nlet b = 2")]),
            result: Layouts.result("ok", id: "w")))
        let layout = Self.layout(write)
        let cell = Self.cell(layout, open: true)
        let pixels = try Self.cellPixels(cell)
        let box = try #require(layout.backdrops.first { if case .border = $0.kind { true } else { false } }).rect
            .offsetBy(dx: TranscriptRowPainter.contentX(width: Self.width), dy: 0)
        let pixelsWide = Int(cell.bounds.width * Self.scale)
        func alpha(_ x: Double, _ y: Double) -> UInt8 {
            pixels[(Int(y * Self.scale) * pixelsWide + Int(x * Self.scale)) * 4 + 3]
        }
        for x in [box.minX, box.maxX - 0.5] {
            for y in [box.minY, box.maxY - 0.5] {
                #expect(alpha(x, y) == 0, "painted outside the corner at \(x), \(y)")
            }
        }
        #expect(alpha(box.midX, box.maxY - 2) != 0, "the last line's wash still draws")
    }

    /// #1441: a card's band is cut to the frame's rounded corners: its top ones open, all four collapsed to the band.
    @Test(arguments: [true, false]) func aCardsBandStaysInsideItsCorners(open: Bool) throws {
        let layout = Self.layout(Self.todos)
        let cell = Self.cell(layout, open: open)
        let pixels = try Self.cellPixels(cell)
        let x = TranscriptRowPainter.contentX(width: Self.width)
        let frame = try #require(layout.backdrops.first { if case .border = $0.kind { true } else { false } }).rect
        let band = try #require(layout.backdrops.first { $0.clip != nil }).rect
        let bottom = open ? frame.maxY : band.maxY
        let pixelsWide = Int(cell.bounds.width * Self.scale)
        func alpha(_ px: Double, _ py: Double) -> UInt8 {
            pixels[(Int(py * Self.scale) * pixelsWide + Int((px + x) * Self.scale)) * 4 + 3]
        }
        for px in [frame.minX, frame.maxX - 0.5] {
            for py in [frame.minY, bottom - 0.5] {
                #expect(alpha(px, py) == 0, "painted outside the corner at \(px), \(py)")
            }
        }
        // The band paints inside (beside the header's text), the area under it doesn't.
        #expect(alpha(frame.midX, band.minY + 3) != 0, "the band draws")
        if open { #expect(alpha(frame.midX, band.maxY + 3) == 0, "no fill under the band") }
    }

    /// A row painted with nothing selected and no thumbnails: no highlight, every file image a loading card.
    @Test func aRowDefaultsToNoSelectionAndLoadingImages() {
        let row = TranscriptRowPainter.Row(layout: Self.layout(Self.prose), width: Self.width, expansion: [:])
        #expect(row.highlights.isEmpty && !row.selectionEmphasized)
        #expect(row.thumbnail("/tmp/a.png") == nil)
    }

    // MARK: Prompts (#1712)

    private static func prompt(_ text: String) -> RowLayout {
        layout(.prompt(UserMessage(id: "p", text: text, parentToolUseID: nil)))
    }

    /// How many pixels are plainly coloured (a tint; label greys are not).
    private static func colouredPixels(_ data: Data) -> Int {
        stride(from: 0, to: data.count, by: 4).count { index in
            let rgb = data[index ..< index + 3]
            return Int(rgb.max() ?? 0) - Int(rgb.min() ?? 0) > 60
        }
    }

    /// The commands known when drawn decide the tint: a changed list redraws the cell, the layout stays.
    @Test func aPromptsKnownCommandIsTinted() throws {
        let cell = Self.cell(Self.prompt("run /ptr:done and /nope"), open: false)
        let window = TestWindow(width: Self.width, height: 200)
        defer { window.close() }
        window.contentView?.addSubview(cell)
        #expect(Self.colouredPixels(try Self.cellPixels(cell)) == 0)
        cell.needsDisplay = false
        cell.commands = KnownCommands(names: ["ptr:done"])
        #expect(cell.needsDisplay)
        #expect(Self.colouredPixels(try Self.cellPixels(cell)) > 0)
        cell.commands = KnownCommands(names: ["other"])
        #expect(Self.colouredPixels(try Self.cellPixels(cell)) == 0)
    }

    /// A clamped prompt's code box fades out with its text instead of ending in a hard edge.
    @Test func aClampedPromptsCodeBoxFades() throws {
        let layout = Self.prompt("```\n" + (1 ... 40).map { "line \($0)" }.joined(separator: "\n") + "\n```")
        let cell = Self.cell(layout, open: false)
        let pixels = try Self.cellPixels(cell)
        let placed = try #require(layout.pieces.first { $0.clipHeight != nil })
        let box = try #require(placed.layout.decorations.compactMap { if case .fill(let rect, _, .code) = $0 { rect } else { nil } }.first)
        let pixelsWide = Int(cell.bounds.width * Self.scale)
        // Right of the code, inside the box: only the box over the bubble.
        let x = TranscriptRowPainter.contentX(width: Self.width) + placed.origin.x + box.maxX - 4
        func colour(_ y: Double) -> [UInt8] {
            let at = (Int((placed.origin.y + y) * Self.scale) * pixelsWide + Int(x * Self.scale)) * 4
            return Array(pixels[at ..< at + 4])
        }
        let bubble = colour(PromptBubbleMetrics.clampHeight + 4)
        #expect(colour(100) != bubble, "the box draws")
        #expect(zip(colour(PromptBubbleMetrics.clampHeight - 0.5), bubble).allSatisfy { abs(Int($0) - Int($1)) <= 2 }, "gone at the cut")
    }
}
#endif
