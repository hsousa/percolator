import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1443: the content block archetype (`ContentBlockFrame`, `TranscriptStyle.ContentBlock`) as code blocks, tables, diffs,
/// tool output, raw JSON tiles and the generated-image placeholder draw it: the code fill, a hairline, the block radius.
@Suite(.timeLimit(.minutes(1))) struct ContentBlockFrameLayoutTests {
    /// A style whose content-block values are none of the defaults: what a layout draws must follow it.
    static let odd: TranscriptStyle = {
        var style = TranscriptStyle.mac
        style.contentBlock.cornerRadius = 7
        style.contentBlock.hairlineOpacity = 0.3
        return style
    }()

    static let styles: [TranscriptStyle] = [.mac, .touch, odd]

    static func context(_ style: TranscriptStyle, width: Double = 700) -> TranscriptLayoutContext {
        TranscriptLayoutContext(width: width, bodySize: style.designBodySize, linkingFiles: false, style: style)
    }

    static func layout(_ row: TranscriptRow, _ style: TranscriptStyle, width: Double = 700) throws -> RowLayout {
        try #require(TranscriptLayoutBuilder.layout(row, version: 1, context: context(style, width: width),
                                                    pieces: TranscriptPieceCache(), markdown: MarkdownBlockCache(countLimit: 50)))
    }

    static func hairline(_ style: TranscriptStyle) -> PieceLayout.FillStyle {
        .label(opacity: style.contentBlock.hairlineOpacity)
    }

    /// The row's content-block frames: each rect drawn as a `.code` fill and a hairline border at the block radius.
    static func frames(_ row: RowLayout, _ style: TranscriptStyle) -> [CGRect] {
        let radius = Double(style.contentBlock.cornerRadius)
        let fills = row.backdrops.filter { $0.kind == .fill(.code) && $0.radius == radius }.map(\.rect)
        let borders = row.backdrops.filter { $0.kind == .border(hairline(style)) && $0.radius == radius }.map(\.rect)
        return fills == borders ? fills : []
    }

    /// No content block keeps the old frame: a `.quaternary` outline or a half-quaternary tile at radius 10.
    static func hasNoOldFrame(_ row: RowLayout) -> Bool {
        !row.backdrops.contains { $0.radius == 10 && ($0.kind == .border(.quaternary) || $0.kind == .fill(.quaternaryHalf)) }
    }

    static func tool(_ name: String, input: JSONValue, result: String? = nil) -> TranscriptRow {
        .tool(ToolRow(id: "u", name: name, input: input,
                      result: result.map { ToolResult(toolUseID: "u", content: $0, isError: false, truncated: false) },
                      children: []))
    }

    // MARK: Markdown

    /// A fenced code block, fitting or scrolling sideways, and its Markdown-preview frame.
    @Test(arguments: styles) func aCodeBlockDrawsTheBlockFrame(style: TranscriptStyle) throws {
        let radius = Double(style.contentBlock.cornerRadius)
        for code in ["let a = 1", "let a = \"" + String(repeating: "wide ", count: 80) + "\""] {
            let row = try Self.layout(.text(id: "r", text: "```swift\n\(code)\n```", isStreaming: false), style)
            let piece = try #require(row.pieces.first).layout
            let full = CGRect(x: 0, y: 0, width: 700, height: piece.height)
            #expect(piece.decorations.first == .fill(full, radius: radius, .code))
            #expect(piece.decorations.last == .border(full, radius: radius, Self.hairline(style)))
        }
        let frame = CodeBlockLayout.frame(code: "# a", language: "markdown", context: Self.context(style), contentHeight: 40,
                                          controls: .init(offersPreview: true))
        let full = CGRect(x: 0, y: 0, width: 700, height: frame.height)
        #expect(frame.decorations.first == .fill(full, radius: radius, .code))
        #expect(frame.decorations.last == .border(full, radius: radius, Self.hairline(style)))
    }

    /// A table, fitting (its own width) or scrolling sideways (the row's), on the code fill inside the hairline.
    @Test(arguments: styles) func aTableDrawsTheBlockFrame(style: TranscriptStyle) throws {
        let radius = Double(style.contentBlock.cornerRadius)
        let wide = String(repeating: "word ", count: 60)
        for markdown in ["| a | b |\n|---|---|\n| 1 | 2 |", "| a | b | c |\n|---|---|---|\n| \(wide) | \(wide) | \(wide) |"] {
            let blocks = AgentMarkdown.parse(markdown, imageScheme: nil)
            let model = try #require(blocks.lazy.compactMap { if case .table(let model) = $0 { model } else { nil } }.first)
            let piece = TableLayout.make(model, context: Self.context(style, width: 300)).piece
            let borders = piece.decorations.compactMap { if case .border(let rect, let r, let fill) = $0 { (rect, r, fill) } else { nil } }
            let border = try #require(borders.first)
            #expect(borders.count == 1 && border.1 == radius && border.2 == Self.hairline(style))
            #expect(piece.decorations.first == .fill(border.0, radius: radius, .code), "the fill under everything")
            #expect(piece.decorations.last == .border(border.0, radius: radius, Self.hairline(style)), "the hairline over it")
        }
    }

    // MARK: Tool bodies

    /// An edit's diff: header strip and lines in one block frame clipping them.
    @Test(arguments: styles) func aDiffDrawsTheBlockFrame(style: TranscriptStyle) throws {
        let input = JSONValue.object(["file_path": .string("/a.swift"), "old_string": .string("a"), "new_string": .string("b")])
        let row = try Self.layout(Self.tool("Edit", input: input, result: "ok"), style)
        let frames = Self.frames(row, style)
        let frame = try #require(frames.first)
        #expect(frames.count == 1 && frame.minX == 0 && frame.width == 700)
        #expect(row.backdrops.first { $0.kind == .border(Self.hairline(style)) }?.clipsPieces == true)
        #expect(Self.hasNoOldFrame(row))
    }

    /// A call's result text: in a block frame, `RawJSONTileMetrics.padding` in; the truncation note under it.
    @Test(arguments: styles) func aResultDrawsInTheBlockFrame(style: TranscriptStyle) throws {
        let row = try Self.layout(.tool(ToolRow(id: "u", name: "Bash", input: .object(["command": .string("ls")]),
                                                result: ToolResult(toolUseID: "u", content: "a\nb", isError: false,
                                                                   truncated: true),
                                                children: [])), style)
        let frame = try #require(Self.frames(row, style).first)
        let padding = Double(RawJSONTileMetrics.padding)
        let text = try #require(row.pieces.first { $0.layout.texts.first?.layout.string.string == "a\nb" })
        #expect(Double(text.origin.x) == padding && frame.minX == 0 && frame.width == 700)
        #expect(abs(Double(text.origin.y) - (frame.minY + padding)) < 0.001)
        #expect(abs(Double(text.origin.y) + text.layout.height + padding - frame.maxY) < 0.001)
        #expect(text.layout.texts.allSatisfy { $0.layout.lines.allSatisfy { $0.width <= 700 - 2 * padding + 0.5 } })
        let note = try #require(row.pieces.last)
        #expect(note.layout.texts.first?.layout.string.string == "Output truncated")
        #expect(note.origin.y >= frame.maxY, "the note is outside the frame")
    }

    /// Long output clamps inside its frame: the fold starts `maxContentHeight` under the text's top, the frame shortens
    /// with it, Show more / Show less inside the frame.
    @Test(arguments: styles) func longOutputClampsInsideItsFrame(style: TranscriptStyle) throws {
        let content = (1 ... 80).map { "line \($0)" }.joined(separator: "\n")
        let row = try Self.layout(Self.tool("Bash", input: .object(["command": .string("ls")]), result: content), style)
        let fold = try #require(row.folds.first { $0.key == "u#output" })
        let text = try #require(row.pieces.first { $0.layout.texts.first?.layout.string.string == content })
        #expect(fold.start == text.origin.y + ToolBodyMetrics.maxContentHeight)
        #expect(fold.end == text.origin.y + text.layout.height)
        let frame = try #require(Self.frames(row, style).first)
        let clamped = FoldGeometry(folds: row.folds, expansion: ["u": true, "u#output": false])
        #expect(abs(Double(clamped.rect(frame).height) - (Double(frame.height) - fold.height)) < 0.001)
        let labels = row.pieces.filter { $0.shownWhen?.key == "u#output" }
        #expect(labels.count == 2 && labels.allSatisfy { $0.origin.y + $0.layout.height <= frame.maxY })
    }

    /// A call without a result shows its raw input in a block frame.
    @Test(arguments: styles) func rawInputDrawsTheBlockFrame(style: TranscriptStyle) throws {
        let row = try Self.layout(Self.tool("Mystery", input: .object(["k": .string("v")])), style)
        let frame = try #require(Self.frames(row, style).first)
        #expect(frame.minX == 0 && frame.width == 700)
        #expect(Self.hasNoOldFrame(row))
    }

    /// "Unrecognized output": the whole row is one block frame.
    @Test(arguments: styles) func unrecognizedOutputDrawsTheBlockFrame(style: TranscriptStyle) throws {
        let row = try Self.layout(.notice(id: "n", .object(["kind": .string("mystery")])), style)
        #expect(Self.frames(row, style) == [CGRect(x: 0, y: 0, width: 700, height: row.height)])
        #expect(Self.hasNoOldFrame(row))
    }

    /// A generating image's placeholder: a block frame `maxContentHeight` square.
    @Test(arguments: styles) func theImagePlaceholderDrawsTheBlockFrame(style: TranscriptStyle) throws {
        let row = try Self.layout(.tool(ToolRow(id: "t", name: "imageGeneration", input: .object([:]), result: nil,
                                                children: [])), style)
        let frame = try #require(Self.frames(row, style).first)
        let side = CGFloat(ToolBodyMetrics.maxContentHeight)
        #expect(frame.size == CGSize(width: side, height: side))
        #expect(abs(row.height - Double(frame.maxY)) < 0.001)
        #expect(Self.hasNoOldFrame(row))
    }

    // MARK: Builder

    @Test(arguments: styles) func theFrameReadsTheStyle(style: TranscriptStyle) {
        let frame = ContentBlockFrame(context: Self.context(style))
        let rect = CGRect(x: 0, y: 4, width: 100, height: 50)
        let radius = Double(style.contentBlock.cornerRadius)
        #expect(frame.backdrops(rect) == [.init(rect: rect, radius: radius, kind: .fill(.code)),
                                          .init(rect: rect, radius: radius, kind: .border(Self.hairline(style)))])
        #expect(frame.backdrops(rect, clipsPieces: true).last?.clipsPieces == true)
        #expect(frame.fill(rect) == .fill(rect, radius: radius, .code))
        #expect(frame.border(rect) == .border(rect, radius: radius, Self.hairline(style)))
    }
}
