import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// How a table is laid out, folded to rows and read aloud (#1567).
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelTableLayoutTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let columns = #"{"id":"s","title":"Status"},{"id":"l","title":"Labels"},{"id":"d","title":"Updated"},{"id":"n","title":"A note","hidden":true},{"id":"go","title":"Session"}"#
    static let row = #"""
    {"id":"a","title":"Fix","subtitle":"#12","body":"x","badges":[{"text":"no"}],"actions":[{"title":"Open","action":{"verb":"copy","text":"o"}}],
     "cells":{"s":{"badges":[{"text":"Todo"}]},"l":{"badges":[{"text":"mac"},{"text":"ios"}]},"d":{"value":{"kind":"date","value":"2027-01-15T06:00:00Z"}},
              "n":{"value":{"kind":"text","value":"Later"}},"go":{"action":{"title":"Start","action":{"verb":"copy","text":"s"}}}},
     "children":[{"id":"b","title":"Child","cells":{"n":{"value":{"kind":"text","value":"Now"}}}}]}
    """#

    static func table(columns: String = columns, rows: String = row, sort: String = "[]") throws -> PanelTable {
        try PanelPresentationTests.decode(PanelTable.self, #"{"id":"t","columns":[\#(columns)],"sort":\#(sort),"sections":[{"id":"x","rows":[\#(rows)]}]}"#)
    }

    private func layout(_ saved: PanelTableColumns? = nil, resizing: PanelColumnResize? = nil) throws -> PanelTableLayout {
        let table = try Self.table()
        return PanelTableLook.layout(of: table, saved: saved, own: PanelTableLook.ownWidths(of: table, geometry: .mac), resizing: resizing, geometry: .mac)
    }

    @Test func columnsAreAsWideAsWhatTheyHold() throws {
        let own = PanelTableLook.ownWidths(of: try Self.table(), geometry: .mac)
        #expect(own["s"] == 112 && own["l"] == 220 && own["d"] == 87 && own["n"] == 140 && own["go"] == 87)
        let hinted = PanelTableLook.ownWidths(of: try Self.table(columns: #"{"id":"l","title":"L","width":"small"},{"id":"n","title":"N","width":"large"},{"id":"e","title":"A very long heading for nothing"}"#), geometry: .mac)
        #expect(hinted == ["l": 84, "n": 220, "e": 140], "a heading widens its column up to a medium one")
    }

    @Test func theLayoutFollowsThePersonsColumns() throws {
        let plain = try layout()
        #expect(plain.columns.map(\.id) == ["s", "l", "d", "go"] && plain.columns.map(\.x) == [0, 112, 332, 419] && plain.width == 506)
        #expect(plain.minWidth(.mac) == CGFloat(758))
        let saved = PanelTableColumns(widths: ["s": 60, "l": 5, "d": 9000], order: ["go", "d"], hidden: ["n": false])
        #expect(try layout(saved).columns.map(\.id) == ["s", "l", "go", "d", "n"])
        #expect(try layout(saved).columns.map(\.width) == [60, 44, 87, 800, 140])
        #expect(try layout(saved, resizing: PanelColumnResize(column: "s", width: 70)).columns[0].width == 70)
    }

    private func stuck(_ sticky: Int, _ saved: PanelTableColumns? = nil, resizing: PanelColumnResize? = nil) throws -> PanelTableLayout {
        let table = try Self.table()
        return PanelTableLook.layout(
            of: table, saved: saved, own: PanelTableLook.ownWidths(of: table, geometry: .mac), resizing: resizing, sticky: sticky, geometry: .mac)
    }

    @Test func theTitleTakesTheWidthItIsGiven() throws {
        #expect(try layout().titleWidth == nil)
        let saved = PanelTableColumns(widths: ["title": 340])
        #expect(try layout(saved).titleWidth == 340 && layout(saved).minWidth(.mac) == 878)
        #expect(try layout(PanelTableColumns(widths: ["title": 3])).titleWidth == 100)
        #expect(try layout(saved, resizing: PanelColumnResize(column: "title", width: 1200)).titleWidth == 1200, "no most")
        let other = try layout(resizing: PanelColumnResize(column: "s", width: 150, title: 400))
        #expect(other.titleWidth == 400 && other.columns[0].width == 150, "it keeps its width while another's edge is dragged")
    }

    @Test func theFirstColumnsStay() throws {
        let one = try stuck(1), two = try stuck(2), none = try stuck(0), many = try stuck(40)
        #expect(one.held.isEmpty && one.rest == one.columns && one.heldWidth == 0)
        #expect(two.held.map(\.id) == ["s"] && two.heldWidth == 112 && two.restWidth == 394)
        #expect(two.rest.map(\.id) == ["l", "d", "go"] && two.rest.map(\.x) == [0, 220, 307])
        #expect(two.minWidth(.mac) == one.minWidth(.mac))
        #expect(none.sticky == 0 && none.held.isEmpty && none.rest == none.columns)
        #expect(many.sticky == 5 && many.rest.isEmpty && many.restWidth == 0)
        #expect(try stuck(-3).sticky == 0)
        #expect(try stuck(2, PanelTableColumns(order: ["d", "s"])).held.map(\.id) == ["d"], "by place: one moved there stays")
    }

    /// 16 before the title's 220, and a small column's 84 for the others.
    @Test func onlyColumnsThatLeaveRoomForOthersStay() throws {
        let layout = try layout()
        func fits(_ wanted: Int, _ width: CGFloat) -> Int { layout.sticky(wanted: wanted, width: width, geometry: .mac) }
        let title = PanelGeometry.mac.tableInset + 220 + 84
        #expect(fits(1, title) == 1 && fits(1, title - 1) == 0)
        #expect(fits(2, title + 112) == 2 && fits(2, title + 111) == 1 && fits(9, 5000) == 5)
        #expect(fits(0, 5000) == 0 && fits(-1, 5000) == 0)
        let wide = try self.layout(PanelTableColumns(widths: ["title": 600]))
        #expect(wide.sticky(wanted: 1, width: 640, geometry: .mac) == 0)
    }

    /// Never wider than the pane, and not a new width at every step of a resize.
    @Test func groupTextsFollowThePaneInSteps() {
        let offset = PanelTableOffset()
        #expect(offset.room == nil)
        for (width, room) in [(500, 480), (519, 480), (520, 520), (39, 39), (0, 0)] as [(CGFloat, CGFloat)] {
            offset.fits(width: width)
            #expect(offset.room == room, "\(width): \(String(describing: offset.room))")
        }
    }

    @Test func aDraggedHeadingIsPlacedAcrossBothParts() throws {
        let two = try stuck(2)
        #expect(two.place(30, inHeld: true, scrolled: 200) == 30)
        #expect(two.place(120, inHeld: true, scrolled: 200) == 320, "past the held ones: over a scrolled one")
        #expect(two.place(250, inHeld: false, scrolled: 200) == 362)
        #expect(two.place(150, inHeld: false, scrolled: 200) == 62, "back over a held one")
        #expect(try stuck(0).place(10, inHeld: false, scrolled: 200) == 10)
    }

    @Test func aHeadingDropsBeforeTheColumnWhoseMiddleItIsLeftOf() throws {
        let layout = try layout()
        #expect(layout.dropTarget(at: -40) == "s" && layout.dropTarget(at: 55) == "s" && layout.dropTarget(at: 57) == "l")
        #expect(layout.dropTarget(at: 500) == nil)
        #expect(layout.dropLine(before: "l") == 112 && layout.dropLine(before: nil) == 506)
    }

    @Test func onlyTouchDrawsRowsInANarrowPane() {
        #expect(PanelTableLook.hasColumns(width: 200, geometry: .mac))
        #expect(!PanelTableLook.hasColumns(width: 559, geometry: .touch) && PanelTableLook.hasColumns(width: 560, geometry: .touch))
    }

    @Test func rowsHoldTheShownColumns() throws {
        let row = try #require(PanelTableLook.rows(of: Self.table(), saved: PanelTableColumns(order: ["l", "s"], hidden: ["n": false])).sections.first?.rows.first)
        #expect(row.badges?.map(\.text) == ["mac", "ios", "Todo"], "in the person's order, never the row's own badges")
        #expect(row.subtitle == "#12 · Later" && row.body == nil && row.cells == nil)
        #expect(row.accessories == [.date("2027-01-15T06:00:00Z")])
        #expect(row.actions?.map(\.title) == ["Open", "Start"])
        #expect(row.children?.first?.subtitle == "Now")
        let hidden = PanelTableLook.rows(of: try Self.table(), saved: PanelTableColumns(hidden: ["go": true])).sections[0].rows[0]
        #expect(hidden.actions?.map(\.title) == ["Open"] && hidden.subtitle == "#12")
    }

    /// A cell's action is the same one in a column and in the row's menu: running in one, it can't start again in the other.
    @Test func aCellsActionKeepsItsKeyAsARow() throws {
        let table = try Self.table(), row = try #require(PanelTableLook.rows(of: table, saved: nil).sections.first?.rows.first)
        let keys = PanelTableLook.actionKeys(of: table, saved: nil)
        #expect(row.actions?.indices.map { keys.action(row, $0) } == [PanelIDs.action(row.id, 0), PanelIDs.cell(row.id, "go")])
        #expect(PanelTableLook.actionKeys(of: table, saved: PanelTableColumns(hidden: ["go": true])) == PanelActionKeys())
        #expect(PanelActionKeys().action(row, 1) == PanelIDs.action(row.id, 1))
    }

    @Test func aRowReadsEachCellAfterItsHeading() throws {
        let table = try Self.table()
        let label = PanelText.rowLabel(table.list.sections[0].rows[0], columns: try layout().columns, now: Self.now)
        #expect(label == "Fix, #12, Status: Todo, Labels: mac, ios, Updated: 2 h, Session: Start")
        #expect(PanelText.rowLabel(table.list.sections[0].rows[0].children![0], columns: try layout().columns, now: Self.now) == "Child")
    }

    @Test func headingsShowThePersonsSortElseTheProgramsLighter() {
        let (s, d) = (PanelTableSort(column: "s"), PanelTableSort(column: "d", descending: true))
        #expect(PanelHeadingSort.of("s", chosen: [], program: [s]) == PanelHeadingSort(descending: false, place: nil, chosen: false))
        #expect(PanelHeadingSort.of("s", chosen: [d], program: [s]) == nil)
        #expect(PanelHeadingSort.of("d", chosen: [s, d], program: nil) == PanelHeadingSort(descending: true, place: 2, chosen: true))
        #expect(PanelText.sortValue(PanelHeadingSort.of("s", chosen: [s, d], program: nil)) == "Sorted ascending, first")
        #expect(PanelText.sortValue(PanelHeadingSort.of("d", chosen: [s, d], program: nil)) == "Sorted descending, second")
        #expect(PanelText.sortValue(PanelHeadingSort.of("s", chosen: [s], program: nil)) == "Sorted ascending" && PanelText.sortValue(nil).isEmpty)
    }
}
