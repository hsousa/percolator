import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A table's columns and sort as the person set them over the program's (#1567).
@Suite(.timeLimit(.minutes(1))) struct PanelTableRulesTests {
    private func table(_ columns: String) throws -> PanelTable {
        let json = #"{"kind":"table","id":"t","columns":[\#(columns)],"sections":[]}"#
        guard case .table(let table) = try PercolatorJSON.decoder().decode(PanelNode.self, from: Data(json.utf8)) else { throw CocoaError(.coderReadCorrupt) }
        return table
    }

    private func column(_ id: String, _ more: String = "") -> String { #"{"id":"\#(id)","title":"\#(id.uppercased())"\#(more)}"# }

    private func abc(_ extra: String...) throws -> PanelTable {
        try table((["title", "a", "b", "c"] + extra).map { column($0, #","sortable":true"#) }.joined(separator: ","))
    }

    private func ids(_ table: PanelTable, _ saved: PanelTableColumns?) -> [String] { PanelTableRules.columns(of: table, saved: saved).map(\.id) }

    @Test func theTitleIsNoColumnAndARepeatedOneCountsOnce() throws {
        let table = try table([column("a"), column("title"), column("a", #","hidden":true"#), column("b")].joined(separator: ","))
        #expect(ids(table, nil) == ["a", "b"])
        #expect(PanelTableRules.title(of: table)?.title == "TITLE")
        #expect(PanelTableRules.shownColumns(of: table, saved: nil).map(\.id) == ["a", "b"])
        #expect(PanelTableRules.title(of: try self.table(column("a"))) == nil)
    }

    @Test func aColumnTheOrderLeavesOutFollowsItsNeighbour() throws {
        let order = PanelTableColumns(order: ["c", "gone", "a", "a", "title"])
        #expect(try ids(abc(), order) == ["c", "a", "b"])
        #expect(try ids(abc("d"), order) == ["c", "d", "a", "b"])
        let first = PanelTableColumns(order: ["c", "b"])
        #expect(try ids(abc(), first) == ["a", "c", "b"], "the program's first one stays first")
        #expect(try ids(abc(), PanelTableColumns(order: ["gone"])) == ["a", "b", "c"])
    }

    @Test func movingKeepsColumnsThatAreGoneAndForgetsTheProgramsOwnOrder() throws {
        let table = try abc()
        let moved = PanelTableRules.moving("c", before: "a", in: table, saved: nil)
        #expect(moved.order == ["c", "a", "b"])
        #expect(PanelTableRules.moving("c", before: nil, in: table, saved: moved).order == nil)
        let gone = PanelTableColumns(widths: ["a": 50], order: ["gone", "a", "b", "c"])
        let result = PanelTableRules.moving("a", before: nil, in: table, saved: gone)
        #expect(result.order == ["gone", "b", "c", "a"] && result.widths == ["a": 50])
        #expect(PanelTableRules.moving("a", before: "a", in: table, saved: moved) == moved)
        #expect(PanelTableRules.moving("title", before: nil, in: table, saved: moved) == moved)
        #expect(PanelTableRules.moving("a", before: "gone", in: table, saved: nil).order == ["b", "c", "a"])
    }

    @Test func aStepPassesTheNextShownColumn() throws {
        let table = try abc()
        let hidden = PanelTableColumns(hidden: ["b": true])
        #expect(PanelTableRules.moving("a", right: true, in: table, saved: hidden)?.order == ["b", "c", "a"])
        #expect(PanelTableRules.moving("c", right: false, in: table, saved: hidden)?.order == ["c", "a", "b"])
        #expect(PanelTableRules.moving("a", right: true, in: table, saved: nil)?.order == ["b", "a", "c"])
        #expect(PanelTableRules.moving("a", right: false, in: table, saved: nil) == nil)
        #expect(PanelTableRules.moving("c", right: true, in: table, saved: nil) == nil)
        #expect(PanelTableRules.moving("b", right: true, in: table, saved: hidden) == nil, "a hidden one doesn't move")
    }

    @Test func onlyWhatDiffersFromTheProgramIsSaved() throws {
        let table = try table([column("a"), column("b", #","hidden":true"#)].joined(separator: ","))
        let (a, b) = (table.columns[0], table.columns[1])
        #expect(PanelTableRules.shownColumns(of: table, saved: nil).map(\.id) == ["a"])
        let shown = PanelTableRules.setting(b, hidden: false, saved: nil)
        #expect(shown.hidden == ["b": false])
        #expect(PanelTableRules.shownColumns(of: table, saved: shown).map(\.id) == ["a", "b"])
        #expect(PanelTableRules.setting(b, hidden: true, saved: shown).isEmpty)
        #expect(PanelTableRules.setting(a, hidden: true, saved: shown).hidden == ["a": true, "b": false])
        let wide = PanelTableRules.resizing("a", to: 120, saved: shown)
        #expect(wide.widths == ["a": 120] && wide.hidden == shown.hidden)
        #expect(PanelTableRules.resizing("a", to: nil, saved: wide) == shown)
    }

    @Test func aHeadingClickCyclesAndAnotherComesSecond() {
        let (a, b, c) = (PanelTableSort(column: "a"), PanelTableSort(column: "b"), PanelTableSort(column: "c"))
        let down = PanelTableSort(column: "a", descending: true)
        #expect(PanelTableRules.clicked("a", sort: []) == [a])
        #expect(PanelTableRules.clicked("a", sort: [a]) == [down])
        #expect(PanelTableRules.clicked("a", sort: [down]) == [])
        #expect(PanelTableRules.clicked("b", sort: [down]) == [down, b])
        #expect(PanelTableRules.clicked("c", sort: [down, b]) == [down, c])
        #expect(PanelTableRules.clicked("a", sort: [a, b]) == [down, b])
        #expect(PanelTableRules.clicked("a", sort: [down, b]) == [b])
    }

    @Test func aSortByAColumnTheTableNoLongerSortsIsNotShown() throws {
        let table = try table([column("a", #","sortable":true"#), column("b")].joined(separator: ","))
        let state = PanelTableSort.value(of: [PanelTableSort(column: "b"), PanelTableSort(column: "a", descending: true)])
        #expect(PanelTableRules.chosenSort(state, in: table) == [PanelTableSort(column: "a", descending: true)])
        #expect(PanelTableRules.chosenSort(.string("x"), in: table).isEmpty && PanelTableRules.chosenSort(nil, in: table).isEmpty)
        #expect(!PanelTableRules.isSortable("title", in: table))
    }
}
