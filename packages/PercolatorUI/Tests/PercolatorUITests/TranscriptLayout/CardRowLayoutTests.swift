import CoreGraphics
import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #742: the last hosted row kinds on the layout core: unrecognized output (`RawJSONTile`) and an answered question card
/// (`AnsweredQuestionsBlock`), so no transcript row keeps a SwiftUI cell.
@Suite(.timeLimit(.minutes(1))) struct CardRowLayoutTests {
    static let context = TranscriptLayoutContext(width: 600, bodySize: TranscriptType.designBodySize, linkingFiles: false)
    static let inset = TranscriptRowInsets.standard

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

    /// A tile on the half-quaternary fill: the caption, then the JSON (caption mono), both primary (#813: secondary
    /// misses 4.5:1 on light), `padding` in.
    @Test func unrecognizedOutputIsACaptionedJSONTile() throws {
        let value = JSONValue.object(["kind": .string("mystery")])
        let row = try Self.layout(.notice(id: "n", value))
        #expect(Self.texts(row) == ["Unrecognized output", value.prettyPrinted])
        let roles = Set(row.pieces.flatMap { $0.layout.texts.flatMap { $0.layout.lines.flatMap { $0.runs.map(\.role) } } })
        #expect(roles == [.primary])
        let backdrop = try #require(row.backdrops.first)
        #expect(backdrop.kind == .fill(.quaternaryHalf) && backdrop.radius == ToolLayout.cornerRadius)
        #expect(backdrop.rect == CGRect(x: 0, y: Self.inset, width: 600, height: row.height - 2 * Self.inset))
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

    // MARK: Answered questions

    static let answered: ToolRow = {
        let input: JSONValue = .object(["questions": .array([
            .object(["question": .string("Layout?"), "header": .string("Card layout")]),
            .object(["question": .string("Color?")]),
        ])])
        let answers = [
            QuestionAnswer(question: "Layout?", answer: "Stacked", notes: "tight", preview: "[A]\n[B]"),
            QuestionAnswer(question: "Color?", answer: "Blue"),
        ]
        let result = ToolResult(toolUseID: "k", content: "answered", isError: false, truncated: false,
                                questionAnswers: answers)
        return ToolRow(id: "k", name: AnsweredQuestions.toolName, input: input, result: result, children: [])
    }()

    /// The card: a checkmark tile, "Answered", then per entry its header, question, arrow + answer, notes and a Preview
    /// toggle; ids as `AnsweredQuestionsBlock`'s.
    @Test func anAnsweredQuestionIsACard() throws {
        let row = try Self.layout(.tool(Self.answered))
        let texts = Self.texts(row)
        for text in ["Answered", "Card layout", "Layout?", "Stacked", "Notes: tight", "Preview", "Color?", "Blue"] {
            #expect(texts.contains(text), "missing \(text)")
        }
        let card = try Self.region(row, "answered-questions-k")
        #expect(card.kind == .container)
        // #766: the group spans the card, its own text only the "Answered" title (a text over the whole card would
        // cover the entries for XCUITest, which then clicks a toggle's edge).
        let title = try #require(card.textRect)
        #expect(title.minY == card.rect.minY && title.height > 0 && title.height < 30, "title \(title) in \(card.rect)")
        #expect(row.regions.dropFirst().allSatisfy { !$0.rect.intersects(title) }, "nothing else on the title")
        #expect(try Self.region(row, "answered-question-k-0").text == "Layout?")
        #expect(try Self.region(row, "answered-answer-k-0").text == "Stacked")
        #expect(try Self.region(row, "answered-notes-k-0").text == "Notes: tight")
        #expect(try Self.region(row, "answered-answer-k-1").text == "Blue")
        #expect(row.regions.first { $0.id == "answered-notes-k-1" } == nil)
        let symbols = row.pieces.flatMap(\.layout.decorations).compactMap { if case .symbol(let s) = $0 { s.name } else { nil } }
        #expect(symbols.contains("checkmark.bubble") && symbols.contains("arrow.turn.down.right"))
        #expect(row.pieces.first.map { Double($0.origin.y) } == Self.inset)
    }

    /// Each preview opens on its own fold (`TranscriptRowState.previewKey`, collapsed by default) under its toggle, with
    /// a chevron; the preview text (`QuestionDraft.previewText`) reads as `answered-preview-<id>-<n>`.
    @Test func aPreviewFoldsUnderItsToggle() throws {
        let row = try Self.layout(.tool(Self.answered))
        let key = TranscriptRowState.previewKey("k", entry: 0)
        let fold = try #require(row.folds.first { $0.key == key })
        #expect(!fold.expandsByDefault && fold.chevron != nil)
        #expect(row.folds.count == 1, "only the entry with a preview")
        let toggle = try Self.region(row, "answered-preview-toggle-k-0")
        #expect(toggle.kind == .toggle && toggle.key == key)
        let preview = try Self.region(row, "answered-preview-k-0")
        #expect(preview.text == QuestionDraft.previewText("[A]\n[B]"))
        #expect(preview.rect.minY >= fold.start && preview.rect.maxY <= fold.end)
        #expect(row.height([key: true]) - row.height([key: false]) == fold.height)
        #expect(row.backdrops.contains { $0.kind == .fill(.quaternaryHalf) })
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

    // MARK: In a subagent

    /// A subagent holding unrecognized output or an answered question is drawn whole (no row keeps it hosted).
    @Test func aSubagentWithCardsIsDrawn() throws {
        let children: [TranscriptRow] = [.notice(id: "n", .string("x")), .tool(Self.answered)]
        let subagent = ToolRow(id: "s", name: "Task", input: .object(["description": .string("Look")]), result: nil,
                               children: children)
        let row = try Self.layout(.tool(subagent))
        #expect(row.regions.contains { $0.id == "answered-questions-k" })
        #expect(Self.texts(row).contains("Unrecognized output"))
    }
}
