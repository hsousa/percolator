import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1440: every line kind (tool, tool group, its live entry and job line, activity, thinking, notice, exit, turn
/// footer mark) draws the line archetype: its mark in `TranscriptStyle.line`'s slot at the glyph size, its text at
/// slot + gap, on Mac, touch and at a larger text size.
@Suite(.timeLimit(.minutes(1))) struct TranscriptLineLayoutTests {
    static let contexts: [TranscriptLayoutContext] = [
        TranscriptLayoutContext(width: 700, bodySize: 15, linkingFiles: false, style: .mac),
        TranscriptLayoutContext(width: 390, bodySize: 17, linkingFiles: false, style: .touch),
        TranscriptLayoutContext(width: 700, bodySize: 21, linkingFiles: false, style: .mac),
    ]

    static func layout(_ row: TranscriptRow, _ context: TranscriptLayoutContext) -> RowLayout {
        TranscriptLayoutBuilder.layout(row, version: 1, context: context, pieces: TranscriptPieceCache(),
                                       markdown: MarkdownBlockCache(countLimit: 50))
    }

    /// The row's leading mark (the symbol at x 0, in row coordinates).
    static func mark(_ row: RowLayout) throws -> (rect: CGRect, pointSize: Double) {
        let marks = row.pieces.flatMap { piece in
            piece.layout.decorations.compactMap { decoration -> (rect: CGRect, pointSize: Double)? in
                guard case .symbol(let slot) = decoration else { return nil }
                return (slot.rect.offsetBy(dx: piece.origin.x, dy: piece.origin.y),
                        slot.pointSize ?? slot.rect.width / StatusRowLayout.symbolWidthRatio)
            }
        }
        return try #require(marks.first { abs($0.rect.minX) < 0.001 })
    }

    /// Where the text `string` starts, in row coordinates.
    static func textX(_ row: RowLayout, _ string: String) throws -> Double {
        let placed = row.pieces.flatMap { piece in
            piece.layout.texts.map { (piece.origin.x + $0.origin.x, $0.layout.string.string) }
        }
        return try #require(placed.first { $0.1.contains(string) }).0
    }

    static func expectMark(_ row: RowLayout, _ line: TranscriptStyle.Line, sourceLocation: SourceLocation = #_sourceLocation)
        throws {
        let mark = try mark(row)
        #expect(near(mark.rect.width, line.markSlot), sourceLocation: sourceLocation)
        #expect(near(mark.pointSize, line.glyphSize), sourceLocation: sourceLocation)
    }

    static func tool(_ id: String, job: ToolJob? = nil, running: Bool = false) -> ToolRow {
        ToolRow(id: id, name: "Bash", input: .object(["command": .string("ls \(id)")]),
                result: running ? nil : ToolResult(toolUseID: id, content: "out", isError: false, truncated: false),
                children: [], activity: running ? ToolActivity(toolUseID: id, checkingPermission: true) : nil, job: job)
    }

    static let job = ToolJob(line: "swift test PercolatorUI \u{B7} 4m", status: nil, isWaiting: false)

    @Test(arguments: contexts) func aToolLineDrawsTheLine(context: TranscriptLayoutContext) throws {
        let line = context.rowStyle.line
        let row = Self.layout(.tool(Self.tool("a", job: Self.job)), context)
        try Self.expectMark(row, line)
        #expect(near(try Self.textX(row, "ls a"), line.markSlot + line.gap))
        #expect(near(try Self.textX(row, "swift test"), line.markSlot + line.gap), "the job line hangs under the title")
    }

    @Test(arguments: contexts) func aToolGroupDrawsTheLine(context: TranscriptLayoutContext) throws {
        let line = context.rowStyle.line
        let row = Self.layout(.toolGroup(ToolGroup(tools: [Self.tool("a"), Self.tool("b", job: Self.job, running: true)])),
                              context)
        try Self.expectMark(row, line)
        #expect(near(try Self.textX(row, "2 commands"), line.markSlot + line.gap))
        // The closed group's live member (laid before the members) and its job line sit under the header's title.
        #expect(near(try Self.textX(row, "ls b"), line.markSlot + line.gap))
        #expect(near(try Self.textX(row, "swift test"), line.markSlot + line.gap))
    }

    @Test(arguments: contexts) func theActivityMarkIsTheToolMark(context: TranscriptLayoutContext) throws {
        let line = context.rowStyle.line
        let row = Self.layout(.activity(TurnActivity(status: .thinking, startedAt: nil)), context)
        let piece = try #require(row.pieces.first)
        let bubbles = try #require(piece.layout.decorations.compactMap { if case .bubbles(let r) = $0 { r } else { nil } }.first)
        let words = try #require(piece.layout.decorations.compactMap {
            if case .activityWords(let slot) = $0 { slot } else { nil }
        }.first)
        let toolMark = try Self.mark(Self.layout(.tool(Self.tool("a")), context))
        #expect(near(bubbles.width, toolMark.pointSize) && near(bubbles.height, line.glyphSize))
        #expect(near(bubbles.midX, toolMark.rect.midX))
        #expect(near(words.x, line.markSlot + line.gap))
        #expect(piece.layout.height >= line.markSlot - 0.001)
    }

    @Test(arguments: contexts) func aThoughtDrawsTheLine(context: TranscriptLayoutContext) throws {
        let line = context.rowStyle.line
        let row = Self.layout(.thinking(id: "t", text: "Let me look.\n\nMore.", isStreaming: false), context)
        try Self.expectMark(row, line)
        #expect(near(try Self.textX(row, "Thought"), line.markSlot + line.gap))
        let bar = try #require(row.pieces.flatMap(\.layout.decorations).compactMap {
            if case .thoughtBar(let r) = $0 { r } else { nil }
        }.first)
        #expect(near(bar.midX, line.markSlot / 2), "the bar hangs under the mark")
    }

    @Test(arguments: contexts) func aNoticeDrawsTheLine(context: TranscriptLayoutContext) throws {
        let line = context.rowStyle.line
        let row = Self.layout(.agentNotice(id: "n", AgentNotice(level: .warning, text: "Heads up")), context)
        try Self.expectMark(row, line)
        #expect(near(try Self.textX(row, "Heads up"), line.markSlot + line.gap))
    }

    @Test(arguments: contexts) func anExitDrawsTheLine(context: TranscriptLayoutContext) throws {
        let line = context.rowStyle.line
        let row = Self.layout(.exit(id: "x", ProcessExit(status: 1, signaled: false, message: "boom")), context)
        try Self.expectMark(row, line)
        #expect(near(try Self.textX(row, "boom"), line.markSlot + line.gap))
    }

    @Test(arguments: contexts) func aTurnFooterMarkDrawsTheLine(context: TranscriptLayoutContext) throws {
        let line = context.rowStyle.line
        let failed = TurnResult(isError: true, subtype: "error", text: "Boom", durationMs: nil, costUSD: nil)
        let row = Self.layout(.turn(id: "t", failed), context)
        try Self.expectMark(row, line)
        #expect(near(try Self.textX(row, "Boom"), line.markSlot + line.gap))
    }

    /// A row of each kind in its own line lays its mark centred on its first text line.
    @Test func aMarkCentresOnItsFirstLine() throws {
        let context = Self.contexts[0]
        let row = Self.layout(.agentNotice(id: "n", AgentNotice(level: .info, text: "Hi")), context)
        let mark = try Self.mark(row)
        let text = try #require(row.pieces.first?.layout.texts.first)
        let first = try #require(text.layout.lines.first)
        #expect(near(mark.rect.midY, text.origin.y + (first.bottom - first.top) / 2))
    }
}
