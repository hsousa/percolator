import CoreGraphics
import CoreText
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #735: turn footers, exits, notices and the activity line on the layout core (ADR 0014).
@Suite(.timeLimit(.minutes(1))) struct StatusRowLayoutTests {
    static let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.designBodySize, linkingFiles: false)

    static func layout(_ row: TranscriptRow, context: TranscriptLayoutContext = context) throws -> RowLayout {
        TranscriptLayoutBuilder.layout(row, version: 1, context: context, pieces: TranscriptPieceCache())
    }

    static func texts(_ row: RowLayout) -> [String] {
        row.pieces.flatMap(\.layout.texts).map(\.layout.string.string)
    }

    static func symbols(_ row: RowLayout) -> [SymbolSlot] {
        row.pieces.flatMap(\.layout.decorations).compactMap { if case .symbol(let slot) = $0 { slot } else { nil } }
    }

    static func roles(_ row: RowLayout) -> Set<TextRole> {
        Set(row.pieces.flatMap(\.layout.texts).flatMap { $0.layout.lines.flatMap(\.runs).map(\.role) })
    }

    static let done = TurnResult(isError: false, subtype: "success", text: nil, durationMs: 252_000, costUSD: 0.126)

    // MARK: Turn footer

    /// A finished turn: duration and cost, secondary, no glyph, no action strip.
    @Test func aFinishedTurnShowsDurationAndCost() throws {
        let row = try Self.layout(.turn(id: "t", Self.done))
        #expect(Self.texts(row) == ["Worked for 4m 12s · $0.13"])
        #expect(Self.symbols(row).isEmpty)
        #expect(Self.roles(row) == [.secondary])
        let text = try #require(row.pieces.first?.layout.texts.first)
        #expect(near(row.height, text.layout.height))
        #expect(row.regions.map(\.text) == ["Worked for 4m 12s · $0.13"])
    }

    /// The provider doesn't report cost: duration only (`ProviderInfo.showsCost` in the context).
    @Test func costFollowsTheProvider() throws {
        var context = Self.context
        context.showsCost = false
        #expect(Self.texts(try Self.layout(.turn(id: "t", Self.done), context: context)) == ["Worked for 4m 12s"])
    }

    /// A failed turn: the warning circle in error red in the icon column, its text in the error role; an interrupt
    /// says so, neutral.
    @Test func aFailedTurnIsAnErrorLine() throws {
        let failed = TurnResult(isError: true, subtype: "error", text: "Boom", durationMs: nil, costUSD: nil)
        let row = try Self.layout(.turn(id: "t", failed))
        #expect(Self.texts(row) == ["Boom"])
        #expect(Self.symbols(row).map(\.name) == ["exclamationmark.circle.fill"])
        #expect(Self.symbols(row).map(\.tint) == [.error])
        #expect(Self.roles(row) == [.error])
        let text = try #require(row.pieces.first?.layout.texts.first)
        let glyph = try #require(Self.symbols(row).first)
        #expect(glyph.rect.minX == 0 && glyph.rect.width == ToolLine.tileSize)
        #expect(near(text.origin.x, ToolLine.tileSize + Double(Spacing.m)))
        let interrupted = TurnResult(isError: true, subtype: "interrupted", text: nil, durationMs: nil, costUSD: nil)
        let stopped = try Self.layout(.turn(id: "t", interrupted))
        #expect(Self.texts(stopped) == ["Interrupted"])
        #expect(Self.symbols(stopped).map(\.name) == ["stop.circle.fill"])
        #expect(Self.symbols(stopped).map(\.tint) == [.secondary])
        #expect(Self.roles(stopped) == [.secondary])
    }

    /// A turn that hit a usage limit since cleared (#1079): "Limit reset" in secondary, no glyph, never the error.
    @Test func aTurnThatHitALimitReadsLimitReset() throws {
        let limited = TurnResult(isError: true, subtype: "error", text: "rate", durationMs: nil, costUSD: nil, hitLimit: true)
        let row = try Self.layout(.turn(id: "t", limited))
        #expect(Self.texts(row) == ["Limit reset"])
        #expect(Self.symbols(row).isEmpty)
        #expect(Self.roles(row) == [.secondary])
    }

    // MARK: Exit

    /// An exit: the error glyph, its title, its message under it in mono (capped at 6 lines), Retry's slot trailing.
    @Test func anExitShowsTitleMessageAndRetrySlot() throws {
        let message = (1 ... 10).map { "trace \($0)" }.joined(separator: "\n")
        let row = try Self.layout(.exit(id: "x", ProcessExit(status: 1, signaled: false, message: message)))
        let texts = try #require(row.pieces.first?.layout.texts)
        try #require(texts.count == 2)
        #expect(texts[0].layout.string.string == ExitRowText.title(ProcessExit(status: 1, signaled: false, message: nil)))
        #expect(texts[1].layout.lines.count == ExitRowText.messageLineLimit)
        #expect(near(texts[1].origin.y, texts[0].origin.y + texts[0].layout.height + Double(Spacing.xs)))
        #expect(Self.symbols(row).map(\.tint) == [.error])
        let retry = try #require(row.pieces.first?.layout.decorations.compactMap { if case .retry(let r) = $0 { r } else { nil } }.first)
        #expect(retry.maxX == 700 && retry.height == StatusRowLayout.retryHeight)
        #expect(texts.allSatisfy { Double($0.origin.x) + ($0.layout.lines.map(\.width).max() ?? 0) <= retry.minX })
        #expect(row.regions.first?.text.hasPrefix(texts[0].layout.string.string + "\ntrace 1") == true)
    }

    /// The sixth line ends with an ellipsis when more is cut.
    @Test func aCutMessageEndsWithAnEllipsis() throws {
        let message = (1 ... 10).map { "trace \($0)" }.joined(separator: "\n")
        let row = try Self.layout(.exit(id: "x", ProcessExit(status: 1, signaled: false, message: message)))
        let text = try #require(row.pieces.first?.layout.texts.last?.layout)
        let last = try #require(text.lines.last)
        let runs = CTLineGetGlyphRuns(last.line) as? [CTRun] ?? []
        let glyphs = runs.reduce(0) { $0 + CTRunGetGlyphCount($1) }
        #expect(glyphs == "trace 6\u{2026}".count)
    }

    /// A cut last line maps its own text: rects and caret indices land on it, not at its start.
    @Test func aCutLastLineMapsItsText() throws {
        let font = TranscriptFonts.system(size: 12)
        let text = TextLayout(TranscriptText.plain("one\ntwo three four\nfive", font: font), x: 0, width: 400, lineSpacing: 0,
                              maxLines: 2)
        try #require(text.lines.count == 2)
        let last = text.lines[1]
        #expect(last.range.location == 4)
        let rects = text.rects(for: NSRange(location: 8, length: 5))  // "three"
        try #require(rects.count == 1)
        #expect(rects[0].minX > 10 && rects[0].width > 10, "\(rects)")
        let caret = text.index(at: CGPoint(x: rects[0].midX, y: Double(last.origin.y)))
        #expect((9 ... 12).contains(caret), "\(caret)")
    }

    /// The daemon's record of an abnormal end, no message: title alone.
    @Test func anAgentExitHasItsReasonsTitle() throws {
        let exit = AgentExit(reason: .daemonRestart, message: nil, at: Date(timeIntervalSince1970: 0))
        let row = try Self.layout(.agentExit(exit))
        #expect(row.id == "agent-exit")
        #expect(Self.texts(row) == [ExitRowText.title(exit)])
    }

    // MARK: Notice

    /// A provider notice: its level's glyph and tint beside the body text, read as "Level: text" by `agent-notice`.
    @Test func aNoticeIsAGlyphBesideItsText() throws {
        for (level, tint) in [(AgentNoticeLevel.info, SymbolSlot.Tint.secondary), (.warning, .waiting), (.error, .error)] {
            let notice = AgentNotice(level: level, text: "Heads up")
            let row = try Self.layout(.agentNotice(id: "n", notice))
            #expect(Self.symbols(row).map(\.name) == [AgentNoticeStyle.symbol(for: level)])
            #expect(Self.symbols(row).map(\.tint) == [tint])
            #expect(Self.texts(row) == ["Heads up"])
            #expect(row.regions.map(\.id) == ["agent-notice"])
            #expect(row.regions.map(\.text) == [AgentNoticeStyle.accessibilityLabel(for: notice)])
        }
    }

    /// A long notice wraps beside the glyph; the row grows with it.
    @Test func aLongNoticeWraps() throws {
        let row = try Self.layout(.agentNotice(id: "n", AgentNotice(level: .info, text: String(repeating: "word ", count: 200))))
        let text = try #require(row.pieces.first?.layout.texts.first)
        #expect(text.layout.lines.count > 1)
        #expect(near(row.height, Double(text.origin.y) + text.layout.height))
    }

    // MARK: Activity

    /// The activity line (#654): the bubbles centred in the tool tile column, the words slot where tool titles start.
    @Test func theActivityLineHasBubblesAndAWordsSlot() throws {
        let start = Date(timeIntervalSince1970: 100)
        let row = try Self.layout(.activity(TurnActivity(status: .thinking, startedAt: start)))
        #expect(row.id == TurnActivity.rowID)
        let piece = try #require(row.pieces.first)
        let decorations = piece.layout.decorations
        let bubbles = try #require(decorations.compactMap { if case .bubbles(let r) = $0 { r } else { nil } }.first)
        let mark = TurnActivityMetrics.markSize(bodySize: Self.context.bodySize)
        #expect(bubbles.width == mark && near(bubbles.midX, ToolLine.tileSize / 2))
        #expect(piece.layout.height >= ToolLine.tileSize)
        #expect(near(bubbles.midY, piece.layout.height / 2))
        let words = try #require(decorations.compactMap { if case .activityWords(let slot) = $0 { slot } else { nil } }.first)
        #expect(words.start == start)
        #expect(near(words.x, ToolLine.tileSize + Double(Spacing.m)))
        #expect(words.baseline > 0 && words.baseline < piece.layout.height)
        #expect(!decorations.contains { if case .spinner = $0 { true } else { false } })
        #expect(near(row.height, piece.layout.height))
        #expect(row.regions.map(\.id) == [TurnActivity.rowID])
    }

    /// What the words slot draws: the word, then from ten seconds on the time ending at `timeEnd`; no time without a
    /// start.
    @Test func theWordsSlotDrawsTheWordThenTheTime() throws {
        let start = Date(timeIntervalSince1970: 100)
        let slot = ActivityWordsSlot(x: 20, height: 20, baseline: 12, fontSize: 15, timeEnd: 400, timeSize: 12, start: start)
        let grey = CGColor(gray: 0.5, alpha: 1)
        let early = ActivityWordsLine(slot, width: 500, now: start.addingTimeInterval(3), wordColour: grey, timeColour: grey)
        #expect(early.runs.map(\.text) == ["Percolating…"])
        let later = ActivityWordsLine(slot, width: 500, now: start.addingTimeInterval(65), wordColour: grey, timeColour: grey)
        try #require(later.runs.count == 2)
        #expect(later.runs[1].text == "1m 5s")
        let wordWidth = CTLineGetTypographicBounds(later.runs[0].line, nil, nil, nil)
        #expect(near(later.runs[1].x + CTLineGetTypographicBounds(later.runs[1].line, nil, nil, nil), 400))
        #expect(later.runs[1].x > wordWidth)
        let noStart = ActivityWordsLine(ActivityWordsSlot(x: 20, height: 20, baseline: 12, fontSize: 15, timeEnd: 400, timeSize: 12, start: nil),
                                        width: 500, now: start.addingTimeInterval(65), wordColour: grey, timeColour: grey)
        #expect(noStart.runs.map(\.text) == ["Percolating…"])
    }

    /// A narrow row: the time goes first, then the word is cut at its end; nothing draws past the width.
    @Test func theWordsFitANarrowRow() throws {
        let start = Date(timeIntervalSince1970: 100)
        let slot = ActivityWordsSlot(x: 20, height: 20, baseline: 12, fontSize: 15, timeEnd: 400, timeSize: 12, start: start)
        let grey = CGColor(gray: 0.5, alpha: 1)
        let now = start.addingTimeInterval(65)
        let wordOnly = ActivityWordsLine(slot, width: 500, now: start.addingTimeInterval(3), wordColour: grey, timeColour: grey)
        let wordWidth = CTLineGetTypographicBounds(try #require(wordOnly.runs.first).line, nil, nil, nil)
        let noTime = ActivityWordsLine(slot, width: wordWidth + 4, now: now, wordColour: grey, timeColour: grey)
        #expect(noTime.runs.count == 1, "no room for the time")
        let cut = ActivityWordsLine(slot, width: wordWidth / 2, now: now, wordColour: grey, timeColour: grey)
        try #require(cut.runs.count == 1)
        #expect(CTLineGetTypographicBounds(cut.runs[0].line, nil, nil, nil) <= wordWidth / 2 + 0.5)
    }

    /// The time is not part of the row's version: a tick lays nothing out.
    @Test func theActivityVersionIgnoresTheClock() {
        let activity = TurnActivity(status: .writing, startedAt: Date(timeIntervalSince1970: 100))
        #expect(TranscriptItem.row(.activity(activity)).contentVersion == TranscriptItem.row(.activity(activity)).contentVersion)
    }
}

/// #1338: status rows carry no vertical insets: the host spaces them (`TranscriptGap`).
extension StatusRowLayoutTests {
    @Test func statusRowsStartAtZeroAndEndAtTheirContent() throws {
        let notice = try Self.layout(.agentNotice(id: "n", AgentNotice(level: .info, text: "hello")))
        let noticePiece = try #require(notice.pieces.first)
        #expect(noticePiece.origin.y == 0 && notice.regions.first?.rect.minY == 0)
        #expect(near(notice.height, noticePiece.layout.height))

        let exit = try Self.layout(.exit(id: "e", ProcessExit(status: 1, signaled: false, message: "boom")))
        let exitPiece = try #require(exit.pieces.first)
        #expect(exitPiece.origin.y == 0 && exit.regions.first?.rect.minY == 0)
        #expect(near(exit.height, exitPiece.layout.height))

        let activity = try Self.layout(.activity(TurnActivity(status: .thinking, startedAt: nil)))
        let activityPiece = try #require(activity.pieces.first)
        #expect(activityPiece.origin.y == 0 && activity.regions.first?.rect.minY == 0)
        #expect(near(activity.height, activityPiece.layout.height))

        let compacting = try Self.layout(.activity(TurnActivity(status: .compacting, startedAt: nil)))
        let card = try #require(compacting.backdrops.first)
        #expect(card.rect.minY == 0 && near(card.rect.maxY, compacting.height))
    }
}
