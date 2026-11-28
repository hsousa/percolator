import CoreGraphics
import CoreText
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #735: turn footers, exits, notices and the activity line on the layout core (ADR 0014).
@Suite(.timeLimit(.minutes(1))) struct StatusRowLayoutTests {
    static let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.designBodySize, linkingFiles: false, actionStrip: 30)
    static let inset = TranscriptRowInsets.standard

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
        let row = try Self.layout(.turn(id: "t", Self.done, limit: nil))
        #expect(Self.texts(row) == ["Worked for 4m 12s · $0.13"])
        #expect(Self.symbols(row).isEmpty)
        #expect(Self.roles(row) == [.secondary])
        let text = try #require(row.pieces.first?.layout.texts.first)
        #expect(near(row.height, 2 * Self.inset + text.layout.height))
        #expect(row.regions.map(\.text) == ["Worked for 4m 12s · $0.13"])
    }

    /// The provider doesn't report cost: duration only (`ProviderInfo.showsCost` in the context).
    @Test func costFollowsTheProvider() throws {
        var context = Self.context
        context.showsCost = false
        #expect(Self.texts(try Self.layout(.turn(id: "t", Self.done, limit: nil), context: context)) == ["Worked for 4m 12s"])
    }

    /// A failed turn: the warning glyph in error red, its text in the error role; an interrupt says so.
    @Test func aFailedTurnIsAnErrorLine() throws {
        let failed = TurnResult(isError: true, subtype: "error", text: "Boom", durationMs: nil, costUSD: nil)
        let row = try Self.layout(.turn(id: "t", failed, limit: nil))
        #expect(Self.texts(row) == ["Boom"])
        #expect(Self.symbols(row).map(\.name) == ["exclamationmark.triangle.fill"])
        #expect(Self.symbols(row).map(\.tint) == [.error])
        #expect(Self.roles(row) == [.error])
        let text = try #require(row.pieces.first?.layout.texts.first)
        let glyph = try #require(Self.symbols(row).first)
        #expect(near(text.origin.x, glyph.rect.maxX + Double(Spacing.s)))
        let interrupted = TurnResult(isError: true, subtype: "interrupted", text: nil, durationMs: nil, costUSD: nil)
        #expect(Self.texts(try Self.layout(.turn(id: "t", interrupted, limit: nil))) == ["Interrupted"])
    }

    /// A turn waiting on the usage limit: the clock in the waiting tone, "Limit reached" in secondary.
    @Test func aLimitedTurnWaits() throws {
        let failed = TurnResult(isError: true, subtype: "error", text: "rate", durationMs: nil, costUSD: nil)
        let limit = AgentLimit(kind: .session, resetsAt: nil)
        let row = try Self.layout(.turn(id: "t", failed, limit: limit))
        #expect(Self.texts(row) == ["Limit reached"])
        #expect(Self.symbols(row).map(\.name) == ["clock.fill"] && Self.symbols(row).map(\.tint) == [.waiting])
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

    /// A provider notice: its level's glyph and tint beside the callout text, read as "Level: text" by `agent-notice`.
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
        #expect(near(row.height, 2 * Self.inset + text.layout.height))
    }

    // MARK: Activity

    /// The activity line: spinner, words, and a time slot after them on their baseline; one fixed height.
    @Test func theActivityLineHasSpinnerWordsAndTimeSlot() throws {
        let start = Date(timeIntervalSince1970: 100)
        let row = try Self.layout(.activity(TurnActivity(status: .thinking, startedAt: start)))
        #expect(row.id == TurnActivity.rowID)
        let piece = try #require(row.pieces.first)
        let text = try #require(piece.layout.texts.first)
        #expect(text.layout.string.string == TurnActivityRules.text(.thinking))
        let decorations = piece.layout.decorations
        let spinner = try #require(decorations.compactMap { if case .spinner(let r) = $0 { r } else { nil } }.first)
        #expect(spinner.width == TurnActivityMetrics.markSize && spinner.minX == 0)
        let elapsed = try #require(decorations.compactMap { if case .elapsed(let slot) = $0 { slot } else { nil } }.first)
        #expect(elapsed.start == start)
        #expect(near(elapsed.x, text.origin.x + PromptLayout.inkWidth(text.layout) + Double(Spacing.s)))
        #expect(near(elapsed.baseline, text.origin.y + text.layout.lines[0].origin.y))
        #expect(piece.layout.height >= TurnActivityMetrics.contentHeight)
        #expect(near(row.height, 2 * Self.inset + piece.layout.height))
        #expect(row.regions.map(\.id) == [TurnActivity.rowID])
    }

    /// No start time: no time slot. Long words stay on one line, cut in the middle.
    @Test func longActivityWordsStayOnOneLine() throws {
        var context = Self.context
        context.width = 160
        let row = try Self.layout(.activity(TurnActivity(status: .tool(String(repeating: "x", count: 200)), startedAt: nil)),
                                  context: context)
        let piece = try #require(row.pieces.first)
        #expect(!piece.layout.decorations.contains { if case .elapsed = $0 { true } else { false } })
        let text = try #require(piece.layout.texts.first)
        try #require(text.layout.lines.count == 1)
        #expect(text.layout.lines[0].width <= 160 - Double(text.origin.x) + 0.5)
    }

    /// The queue chip (#1073) follows the words in the time's place, tinted while waiting; the row keeps its height.
    @Test(arguments: [true, false])
    func theQueueChipTakesTheTimesPlace(waiting: Bool) throws {
        let queue = TurnActivity.Queue(text: "Queued \u{B7} 1st", isWaiting: waiting)
        let start = Date(timeIntervalSince1970: 100)
        let plain = try Self.layout(.activity(TurnActivity(status: .tool("Bash"), startedAt: start)))
        let row = try Self.layout(.activity(TurnActivity(status: .tool("Bash"), startedAt: start, queue: queue)))
        let piece = try #require(row.pieces.first)
        try #require(piece.layout.texts.count == 2)
        let words = piece.layout.texts[0], chip = piece.layout.texts[1]
        #expect(chip.layout.string.string == queue.text)
        #expect(!piece.layout.decorations.contains { if case .elapsed = $0 { true } else { false } })
        let fills = piece.layout.decorations.compactMap {
            if case .fill(let rect, _, let style) = $0 { (rect, style) } else { nil }
        }
        let fill = try #require(fills.first)
        #expect(fill.1 == (waiting ? .waitingWash : .quaternaryHalf))
        #expect(fill.0.minX >= Double(words.origin.x) + PromptLayout.inkWidth(words.layout))
        #expect(near(Double(chip.origin.x), Double(fill.0.minX) + Double(Spacing.s)))
        #expect(fill.0.maxX <= Self.context.width + 0.5)
        #expect(near(row.height, plain.height))
        #expect(row.regions.map(\.text) == ["\(TurnActivityRules.text(.tool("Bash"))), \(queue.text)"])
    }

    /// Narrow: the words keep up to half, the chip is cut in the middle, both stay inside the row on one line.
    @Test func aLongQueueNoteIsCutInsideANarrowRow() throws {
        var context = Self.context
        context.width = 220
        let queue = TurnActivity.Queue(text: String(repeating: "Queued behind ", count: 20), isWaiting: true)
        let row = try Self.layout(
            .activity(TurnActivity(status: .tool(String(repeating: "x", count: 200)), startedAt: nil, queue: queue)), context: context)
        let piece = try #require(row.pieces.first)
        try #require(piece.layout.texts.count == 2)
        for placed in piece.layout.texts {
            try #require(placed.layout.lines.count == 1)
            #expect(Double(placed.origin.x) + placed.layout.lines[0].width <= context.width + 0.5)
        }
        #expect(piece.layout.texts[1].layout.lines[0].width > 60)
    }

    @Test func theActivityVersionFollowsTheQueueNote() {
        func version(_ text: String?) -> Int {
            let queue = text.map { TurnActivity.Queue(text: $0, isWaiting: true) }
            return TranscriptItem.row(.activity(TurnActivity(status: .tool("Bash"), startedAt: nil, queue: queue))).contentVersion
        }
        #expect(version(nil) != version("a"))
        #expect(version("a") != version("b"))
    }

    /// The time is not part of the row's version: a tick lays nothing out.
    @Test func theActivityVersionIgnoresTheClock() {
        let activity = TurnActivity(status: .writing, startedAt: Date(timeIntervalSince1970: 100))
        #expect(TranscriptItem.row(.activity(activity)).contentVersion == TranscriptItem.row(.activity(activity)).contentVersion)
    }
}
