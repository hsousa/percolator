import CoreGraphics
import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #742: the last hosted row kinds on the layout core: unrecognized output (`RawJSONTile`) and a question record
/// (`QuestionRecordBlock`, #939), so no transcript row keeps a SwiftUI cell (the pending question card is hosted).
@Suite(.timeLimit(.minutes(1))) struct CardRowLayoutTests {
    static let context = TranscriptLayoutContext(width: 600, bodySize: TranscriptType.designBodySize, linkingFiles: false)

    static func layout(_ row: TranscriptRow) throws -> RowLayout {
        TranscriptLayoutBuilder.layout(row, version: 1, context: context, pieces: TranscriptPieceCache(),
                                                    markdown: MarkdownBlockCache(countLimit: 10))
    }

    static func texts(_ row: RowLayout) -> [String] {
        row.pieces.flatMap { $0.layout.texts.map(\.layout.string.string) }
    }

    static func region(_ row: RowLayout, _ id: String) throws -> AccessibleRegion {
        try #require(row.regions.first { $0.id == id })
    }

    // MARK: Unrecognized output

    /// A content block (#1443): the caption, then the JSON (caption mono), both primary (#813: secondary
    /// misses 4.5:1 on light), `padding` in.
    @Test func unrecognizedOutputIsACaptionedJSONTile() throws {
        let value = JSONValue.object(["kind": .string("mystery")])
        let row = try Self.layout(.notice(id: "n", value))
        #expect(Self.texts(row) == ["Unrecognized output", value.prettyPrinted])
        let roles = Set(row.pieces.flatMap { $0.layout.texts.flatMap { $0.layout.lines.flatMap { $0.runs.map(\.role) } } })
        #expect(roles == [.primary])
        let backdrop = try #require(row.backdrops.first)
        #expect(row.backdrops == ContentBlockFrame(context: Self.context).backdrops(backdrop.rect))
        #expect(backdrop.rect == CGRect(x: 0, y: 0, width: 600, height: row.height))
        let padding = Double(RawJSONTileMetrics.padding)
        #expect(row.pieces.allSatisfy { $0.origin.x == padding })
        #expect(row.folds.isEmpty, "short JSON: no Show more")
        #expect(row.regions.map(\.text).contains(value.prettyPrinted))
    }

    /// JSON past `maxBodyHeight` is cut there under a fade with Show more / Show less (key `<id>#output`, collapsed by
    /// default); the tile follows the fold.
    @Test func longJSONFoldsAtItsCap() throws {
        let value = JSONValue.array((0 ..< 80).map { .string("line \($0)") })
        let row = try Self.layout(.notice(id: "n", value))
        let fold = try #require(row.folds.first)
        #expect(fold.key == "n" + ToolLayout.outputSuffix && !fold.expandsByDefault)
        #expect(row.height([:]) < row.height([fold.key: true]))
        #expect(row.regions.contains { $0.kind == .toggle && $0.key == fold.key })
        #expect(Self.texts(row).contains("Show more") && Self.texts(row).contains("Show less"))
    }

    /// A huge payload lays out at most `maxNoticeCharacters` of its JSON, ending in an ellipsis line: every open (and
    /// each kept width) pays for what Show more can reasonably show, not megabytes.
    @Test func aHugePayloadLaysOutACappedPart() throws {
        let value = JSONValue.array((0 ..< 20_000).map { .string("entry number \($0)") })
        let row = try Self.layout(.notice(id: "n", value))
        let json = try #require(Self.texts(row).first { $0.hasPrefix("[") })
        #expect(json.utf16.count <= CardRowLayout.maxNoticeCharacters + 2)
        #expect(json.hasSuffix("\n…"))
        #expect(value.prettyPrinted.hasPrefix(String(json.dropLast(2))))
    }

    // MARK: Question records (#939)

    static let input: JSONValue = .object(["questions": .array([
        .object([
            "question": .string("Layout?"), "header": .string("Card layout"),
            "options": .array([
                .object(["label": .string("Stacked (Recommended)"), "description": .string("One column."), "preview": .string("[A]\n[B]")]),
                .object(["label": .string("Side by side")]),
            ]),
        ]),
        .object([
            "question": .string("Color?"), "multiSelect": .bool(true),
            "options": .array([.object(["label": .string("Red")]), .object(["label": .string("Blue")])]),
        ]),
    ])])

    static let answered: ToolRow = {
        let answers = [
            QuestionAnswer(question: "Layout?", answer: "Stacked (Recommended)", notes: "tight", preview: "[A]\n[B]"),
            QuestionAnswer(question: "Color?", answer: "Blue, Teal"),
        ]
        let result = ToolResult(toolUseID: "k", content: "answered", isError: false, truncated: false,
                                questionAnswers: answers)
        return ToolRow(id: "k", name: AnsweredQuestions.toolName, input: input, result: result, children: [])
    }()

    static func symbols(_ row: RowLayout) -> [SymbolSlot] {
        row.pieces.flatMap(\.layout.decorations).compactMap { if case .symbol(let s) = $0 { s } else { nil } }
    }

    static func piece(_ row: RowLayout, text: String) throws -> RowLayout.PlacedPiece {
        try #require(row.pieces.first { $0.layout.texts.contains { $0.layout.string.string == text } })
    }

    /// Collapsed: a tile with ✓ "Answered · 2 questions" and Show questions, then per entry its question, ↳ the shown
    /// answer and the note; the group (`question-record-<id>`) reads its title only (#766).
    @Test func anAnsweredQuestionIsACompactRecord() throws {
        let row = try Self.layout(.tool(Self.answered))
        let texts = Self.texts(row)
        for text in ["Answered · 2 questions", "Show questions", "Hide questions", "Layout?", "Stacked", "Note: tight",
                     "Color?", "Blue, Teal"] {
            #expect(texts.contains(text), "missing \(text)")
        }
        let card = try Self.region(row, "question-record-k")
        #expect(card.kind == .container && card.text == "Answered · 2 questions")
        let title = try #require(card.textRect)
        #expect(title.minY > card.rect.minY && title.height > 0 && title.height < 30, "title \(title) in \(card.rect)")
        #expect(row.regions.dropFirst().allSatisfy { !$0.rect.intersects(title) }, "nothing else on the title")
        #expect(try Self.region(row, "answered-question-k-0").text == "Layout?")
        #expect(try Self.region(row, "answered-answer-k-0").text == "Stacked")
        #expect(try Self.region(row, "answered-notes-k-0").text == "Note: tight")
        #expect(try Self.region(row, "answered-answer-k-1").text == "Blue, Teal")
        #expect(row.regions.first { $0.id == "answered-notes-k-1" } == nil)
        let check = try #require(Self.symbols(row).first { $0.name == "checkmark.circle.fill" })
        #expect(check.tint == .success)
        #expect(!row.backdrops.contains { $0.kind == .fill(.quaternaryHalf) && $0.rect.minY == 0 }, "no fill (#1442)")
    }

    /// #1442: the record and its read-only cards take the plain card frame from the style (`CardFrame`): no fill, the
    /// hairline at the card radius, the plain band over the header (never the needs-you tint), content inset by the
    /// card padding.
    @Test(arguments: [TranscriptStyle.mac, CardFrameLayoutTests.odd]) func theRecordTakesThePlainCardFrame(
        style: TranscriptStyle
    ) throws {
        let card = style.card
        let entries = try #require(QuestionRecord.make(for: Self.answered)).entries.count
        let context = TranscriptLayoutContext(width: 600, bodySize: TranscriptType.designBodySize, linkingFiles: false,
                                              style: style)
        let row = TranscriptLayoutBuilder.layout(.tool(Self.answered), version: 1, context: context,
                                                 pieces: TranscriptPieceCache(), markdown: MarkdownBlockCache(countLimit: 10))
        let hairline = RowLayout.Backdrop.Kind.border(.label(opacity: card.hairlineOpacity))
        let band = RowLayout.Backdrop.Kind.fill(.label(opacity: card.bandOpacity))
        let frames = row.backdrops.filter { $0.kind == hairline }
        let outer = try #require(frames.first { $0.rect.minY == 0 && $0.rect.minX == 0 })
        #expect(outer.rect.width == 600 && outer.radius == Double(card.cornerRadius))
        #expect(frames.count == 1 + entries, "the record and each read-only card")
        #expect(row.backdrops.filter { $0.kind == band }.count == 1 + entries, "a band over every header")
        // Besides the frames and bands only the sent preview's box (its own fill, never a tint).
        let others = row.backdrops.filter { $0.kind != hairline && $0.kind != band }
        #expect(others.allSatisfy { $0.kind == .fill(.quaternaryHalf) && $0.radius < Double(card.cornerRadius) },
                "\(others.map(\.kind))")
        let title = try #require(try Self.region(row, "question-record-k").textRect)
        let headerBand = try #require(row.backdrops.first { $0.kind == band && $0.rect.minY == 0 })
        #expect(title.minY >= Double(context.rowStyle.card.padding) - 0.5 && title.maxY <= headerBand.rect.maxY)
        let question = try Self.region(row, "answered-question-k-0")
        #expect(question.rect.minY >= headerBand.rect.maxY + Double(context.rowStyle.card.padding) - 0.5)
    }

    /// #1444: the record's marks are line marks from the style, never its own sizes: the status symbol at the line glyph
    /// (entries indent by glyph + gap), each option's mark in the line slot at the line glyph with the line gap before its
    /// label; options not chosen dim, and the preview box rounds, by the request card's values.
    @Test(arguments: [TranscriptStyle.mac, Self.oddMarks]) func theRecordDrawsLineMarks(style: TranscriptStyle) throws {
        let context = TranscriptLayoutContext(width: 600, bodySize: TranscriptType.designBodySize, linkingFiles: false,
                                              style: style)
        let row = TranscriptLayoutBuilder.layout(.tool(Self.answered), version: 1, context: context,
                                                 pieces: TranscriptPieceCache(), markdown: MarkdownBlockCache(countLimit: 10))
        let line = context.rowStyle.line
        let status = try #require(Self.symbols(row).first { $0.name == "checkmark.circle.fill" })
        #expect(status.pointSize == line.glyphSize && status.rect.width == line.glyphSize)
        let statusPiece = try #require(row.pieces.first { piece in
            piece.layout.decorations.contains { if case .symbol(let s) = $0 { s.name == status.name } else { false } }
        })
        let question = try Self.region(row, "answered-question-k-0")
        #expect(abs(question.rect.minX - statusPiece.origin.x - (line.glyphSize + line.gap)) < 0.01)

        let chosen = try #require(row.pieces.first { piece in
            piece.layout.decorations.contains { if case .symbol(let s) = $0 { s.name == "largecircle.fill.circle" } else { false } }
        })
        let mark = try #require(chosen.layout.decorations.lazy.compactMap { if case .symbol(let s) = $0 { s } else { nil } }.first)
        #expect(mark.rect.width == line.markSlot && mark.rect.height == line.markSlot && mark.pointSize == line.glyphSize)
        let label = try Self.region(row, "record-option-k-0-0")
        #expect(abs(label.rect.minX - chosen.origin.x - (line.markSlot + line.gap)) < 0.01)
        #expect(try Self.piece(row, text: "Side by side").opacity == style.requestCard.dimmedOpacity)
        let preview = try #require(row.backdrops.first { $0.kind == .fill(.quaternaryHalf) })
        #expect(preview.radius == Double(style.requestCard.previewCornerRadius))
    }

    /// Line and request-card values no other style shares, so a record drawing its own sizes fails.
    nonisolated static let oddMarks: TranscriptStyle = {
        var style = TranscriptStyle.mac
        style.line.markSlot = 23
        style.line.glyphSize = 13
        style.line.gap = 5
        style.requestCard.dimmedOpacity = 0.3
        style.requestCard.previewCornerRadius = 3
        return style
    }()

    /// The toggle expands the record (the row's own key, collapsed by default) into the full cards read-only: the compact
    /// entries are an inverted band of the same key, the cards a normal one; the toggle reads Show/Hide.
    @Test func theRecordExpandsToTheReadOnlyCards() throws {
        let row = try Self.layout(.tool(Self.answered))
        let folds = row.folds.filter { $0.key == "k" }
        let compact = try #require(folds.first { $0.inverted })
        let cards = try #require(folds.first { !$0.inverted })
        #expect(folds.count == 2 && !compact.expandsByDefault && !cards.expandsByDefault)
        #expect(compact.end <= cards.start)
        #expect(row.height(["k": false]) == row.height - cards.height)
        #expect(row.height(["k": true]) == row.height - compact.height)
        let toggle = try Self.region(row, "question-record-toggle-k")
        #expect(toggle.kind == .toggle && toggle.text == "Hide questions" && toggle.collapsedText == "Show questions")
        #expect(toggle.key == nil || toggle.key == "k")
        // The cards: eyebrow, question, every option (the chosen one ticked, the others dimmed), the typed answer, the note.
        for text in ["CARD LAYOUT", "Side by side", "Recommended", "One column.", "Red", "Teal", "tight"] {
            #expect(Self.texts(row).contains(text), "missing \(text)")
        }
        let question = try Self.region(row, "record-question-k-0")
        #expect(question.text == "Layout?" && question.rect.minY >= cards.start && question.rect.maxY <= cards.end)
        #expect(try Self.region(row, "record-option-k-0-0").text == "Stacked")
        #expect(try Self.region(row, "record-other-k-1").text == "Teal")
        #expect(try Self.region(row, "record-notes-k-0").text == "tight")
        #expect(try Self.piece(row, text: "Side by side").opacity < 1)
        #expect(try Self.piece(row, text: "Red").opacity < 1)
        let marks = Self.symbols(row).map(\.name)
        #expect(marks.contains("largecircle.fill.circle") && marks.contains("circle"))
        #expect(marks.contains("checkmark.square.fill") && marks.contains("square"))
        let preview = try Self.region(row, "answered-preview-k-0")
        #expect(preview.text == QuestionDraft.previewText("[A]\n[B]"))
        #expect(preview.rect.minY >= cards.start && preview.rect.maxY <= cards.end)
    }

    /// Skipped and not answered: the same record, grey, no answer lines; expanded, nothing is ticked or dimmed.
    @Test(arguments: [
        (ToolResult(toolUseID: "s", content: "The user skipped this question", isError: true, truncated: false), "Skipped"),
        (ToolResult(toolUseID: "s", content: "[Request interrupted by user for tool use]", isError: true, truncated: false),
         "Not answered · turn stopped"),
        (nil, "Not answered · turn stopped"),
    ])
    func unansweredRecordsAreGrey(result: ToolResult?, title: String) throws {
        let tool = ToolRow(id: "s", name: AnsweredQuestions.toolName, input: Self.input, result: result, children: [])
        let row = try Self.layout(.tool(tool))
        #expect(try Self.region(row, "question-record-s").text == title)
        #expect(try Self.region(row, "answered-question-s-0").text == "Layout?")
        #expect(row.regions.allSatisfy { !($0.id ?? "").hasPrefix("answered-answer-") })
        #expect(!Self.symbols(row).contains { $0.tint == .success })
        #expect(try Self.piece(row, text: "Side by side").opacity == 1)
        #expect(!Self.symbols(row).map(\.name).contains("largecircle.fill.circle"))
    }

    /// A preview wider than the card scrolls sideways in a clip slot instead of wrapping (`QuestionPreviewBox` is
    /// `fixedSize`).
    @Test func aWidePreviewScrollsSideways() throws {
        let wide = String(repeating: "x", count: 400)
        let answers = [QuestionAnswer(question: "Q?", answer: "A", preview: wide)]
        let result = ToolResult(toolUseID: "w", content: "answered", isError: false, truncated: false, questionAnswers: answers)
        let tool = ToolRow(id: "w", name: AnsweredQuestions.toolName, input: .object([:]), result: result, children: [])
        let row = try Self.layout(.tool(tool))
        let clips = row.pieces.flatMap(\.layout.decorations).compactMap { if case .clip(let slot) = $0 { slot } else { nil } }
        let clip = try #require(clips.first)
        #expect(clip.contentWidth > clip.rect.width)
        #expect(clip.text == wide)
    }

    /// A success without answers (a daemon before #407) stays a tool line.
    @Test func aSuccessWithoutAnswersIsAToolLine() throws {
        let result = ToolResult(toolUseID: "o", content: "ok", isError: false, truncated: false)
        let row = try Self.layout(.tool(ToolRow(id: "o", name: AnsweredQuestions.toolName, input: Self.input, result: result, children: [])))
        #expect(row.regions.allSatisfy { $0.id != "question-record-o" })
    }

    // MARK: In a subagent

    /// A subagent holding unrecognized output or an answered question is drawn whole (no row keeps it hosted).
    @Test func aSubagentWithCardsIsDrawn() throws {
        let children: [TranscriptRow] = [.notice(id: "n", .string("x")), .tool(Self.answered)]
        let subagent = ToolRow(id: "s", name: "Task", input: .object(["description": .string("Look")]), result: nil,
                               children: children)
        let row = try Self.layout(.tool(subagent))
        #expect(row.regions.contains { $0.id == "question-record-k" })
        #expect(Self.texts(row).contains("Unrecognized output"))
    }
}

/// #1338: cards have no vertical insets.
extension CardRowLayoutTests {
    @Test func cardsStartAtZeroAndEndAtTheirTile() throws {
        let notice = try Self.layout(.notice(id: "n", .object(["kind": .string("mystery")])))
        let tile = try #require(notice.backdrops.first)
        #expect(tile.rect.minY == 0 && tile.rect.maxY == notice.height)

        let record = try Self.layout(.tool(Self.answered))
        let card = try #require(record.regions.first { $0.id?.hasPrefix("question-record-") == true && $0.kind == .container })
        #expect(card.rect.minY == 0 && card.rect.maxY == record.height)
    }
}
