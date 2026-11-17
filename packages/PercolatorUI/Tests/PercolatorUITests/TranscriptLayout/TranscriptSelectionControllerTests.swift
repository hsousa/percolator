import Foundation
import Testing
@testable import PercolatorUI

/// #740: the table's selection, outside any cell: copy, Select All scope, rows going, empty selections.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TranscriptSelectionControllerTests {
    final class Fixture {
        var layouts: [String: RowLayout] = [:]
        var expansion: Expansion = [:]
        var copied: [String] = []
        var changes: [(TranscriptSelection?, TranscriptSelection?)] = []
    }

    static func make(_ fixture: Fixture) -> TranscriptSelectionController {
        let controller = TranscriptSelectionController(
            pasteboard: { MessagePasteboard { [fixture] in fixture.copied.append($0) } },
            layout: { [fixture] in fixture.layouts[$0] }, expansion: { [fixture] _ in fixture.expansion })
        controller.onChange = { [fixture] in fixture.changes.append(($0, $1)) }
        return controller
    }

    static func range(_ row: String, _ start: Int, _ end: Int) -> TranscriptSelection {
        TranscriptSelection(TranscriptTextPosition(row: row, text: 0, offset: start),
                            TranscriptTextPosition(row: row, text: 0, offset: end))
    }

    @Test func copyWritesTheSelectedTextWithTheRowOffScreen() throws {
        let fixture = Fixture()
        fixture.layouts["r"] = try TranscriptSelectionTests.reply("Hello world")
        let controller = Self.make(fixture)
        #expect(!controller.copy())
        controller.select(Self.range("r", 6, 11))
        #expect(controller.copy())
        #expect(fixture.copied == ["world"])
    }

    @Test func anEmptySelectionIsNoneAndUnchangedSelectionsTellNobody() throws {
        let fixture = Fixture()
        fixture.layouts["r"] = try TranscriptSelectionTests.reply("Hello")
        let controller = Self.make(fixture)
        controller.select(Self.range("r", 2, 2))
        #expect(controller.selection == nil)
        #expect(fixture.changes.isEmpty)
        controller.select(Self.range("r", 0, 2))
        controller.select(Self.range("r", 0, 2))
        #expect(fixture.changes.count == 1)
        #expect(controller.selection(in: "r") == Self.range("r", 0, 2))
        #expect(controller.selection(in: "other") == nil)
    }

    /// Select All is the asking (focused) row's, replacing a selection in another; a row not drawn selects nothing.
    @Test func selectAllTakesTheAskingRow() throws {
        let fixture = Fixture()
        fixture.layouts["r"] = try TranscriptSelectionTests.reply("Hello world")
        fixture.layouts["s"] = try TranscriptSelectionTests.reply("Other", id: "s")
        let controller = Self.make(fixture)
        controller.selectAll(in: "gone")
        #expect(controller.selection == nil)
        controller.select(Self.range("r", 0, 1))
        controller.selectAll(in: "s")
        #expect(controller.copiedText == "Other")
        #expect(controller.selection(in: "r") == nil)
    }

    @Test func aGoneOrNoLongerDrawnRowDropsTheSelection() throws {
        let fixture = Fixture()
        fixture.layouts["r"] = try TranscriptSelectionTests.reply("Hello")
        let controller = Self.make(fixture)
        controller.select(Self.range("r", 0, 5))
        controller.retain(ids: ["r"])
        #expect(controller.selection != nil)
        fixture.layouts["r"] = nil
        controller.retain(ids: ["r"])
        #expect(controller.selection == nil)
        fixture.layouts["r"] = try TranscriptSelectionTests.reply("Hello")
        controller.select(Self.range("r", 0, 5))
        controller.retain(ids: ["x"])
        #expect(controller.selection == nil)
    }

    /// A thought collapsed after selecting it copies nothing (what doesn't show isn't copied); expanded again it does.
    @Test func copyFollowsTheRowsExpansion() throws {
        let fixture = Fixture()
        let row = try #require(TranscriptLayoutBuilder.layout(.thinking(id: "t", text: "a thought", isStreaming: false),
                                                              version: 1, context: ProseBlockLayoutTests.context,
                                                              pieces: TranscriptPieceCache(),
                                                              markdown: MarkdownBlockCache(countLimit: 5)))
        fixture.layouts["t"] = row
        fixture.expansion = [row.expansionID: true]
        let controller = Self.make(fixture)
        controller.select(Self.range("t", 0, 9))
        #expect(controller.copiedText == "a thought")
        fixture.expansion = [:]
        #expect(controller.copiedText == nil)
        #expect(!controller.copy())
    }

    /// A streamed row whose text got shorter copies what is left of the range.
    @Test func aShorterVersionClampsTheCopy() throws {
        let fixture = Fixture()
        fixture.layouts["r"] = try TranscriptSelectionTests.reply("Hello world")
        let controller = Self.make(fixture)
        controller.select(Self.range("r", 6, 11))
        fixture.layouts["r"] = try TranscriptSelectionTests.reply("Hello wo")
        #expect(controller.copiedText == "wo")
    }
}
