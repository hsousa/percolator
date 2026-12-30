import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorUI

/// Nested list rows (#1436, spec "List, section, row" Nesting): the drawn outline, ←/→, indents and accessibility.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelOutlineTests {
    /// run > (job > step, job2), leaf; `other` with an empty children list.
    static func rows() throws -> [PanelRow] {
        try PanelPresentationTests.decode([PanelRow].self, #"""
        [{"id":"run","title":"Run","children":[
           {"id":"job","title":"Job","children":[{"id":"step","title":"Step"}]},
           {"id":"job2","title":"Job 2"}]},
         {"id":"leaf","title":"Leaf"},
         {"id":"other","title":"Other","children":[]}]
        """#)
    }

    @Test func theOutlineListsRowsDepthFirstWithDepthParentAndDisclosure() throws {
        let outline = PanelListRules.outline(try Self.rows()) { _ in false }
        #expect(outline.map(\.id) == ["run", "job", "step", "job2", "leaf", "other"])
        #expect(outline.map(\.depth) == [0, 1, 2, 1, 0, 0])
        #expect(outline.map(\.parentID) == [nil, "run", "job", "run", nil, nil])
        #expect(outline.map(\.disclosure) == [.expanded, .expanded, .none, .none, .none, .none])
    }

    @Test func aCollapsedRowHidesEveryDescendant() throws {
        let rows = try Self.rows()
        let jobShut = PanelListRules.outline(rows) { $0.id == "job" }
        #expect(jobShut.map(\.id) == ["run", "job", "job2", "leaf", "other"])
        #expect(jobShut[1].disclosure == .collapsed)
        let allShut = PanelListRules.outline(rows) { _ in true }
        #expect(allShut.map(\.id) == ["run", "leaf", "other"])
        #expect(allShut.map(\.disclosure) == [.collapsed, .none, .none])
    }

    @Test func visibleRowsLeaveOutCollapsedSectionsAndCollapsedRowsDescendants() throws {
        let sections = try PanelPresentationTests.decode([PanelSection].self, #"""
        [{"id":"a","collapsible":true,"collapsed":true,"rows":[{"id":"1","title":"One"}]},
         {"id":"b","rows":[{"id":"2","title":"Two","children":[{"id":"3","title":"Three"}]},{"id":"4","title":"Four"}]}]
        """#)
        let open = PanelListRules.visibleRows(sections, isCollapsed: { $0.collapsed == true }, isRowCollapsed: { _ in false })
        #expect(open.map(\.id) == ["2", "3", "4"])
        let shut = PanelListRules.visibleRows(sections, isCollapsed: { $0.collapsed == true }, isRowCollapsed: { $0.id == "2" })
        #expect(shut.map(\.id) == ["2", "4"])
    }

    @Test func rightExpandsThenEntersTheFirstChild() throws {
        let rows = try Self.rows()
        let shut = PanelListRules.outline(rows) { $0.id == "run" }
        #expect(PanelListRules.outlineMove(.right, selection: ["run"], in: shut) == .expand("run"))
        let open = PanelListRules.outline(rows) { _ in false }
        #expect(PanelListRules.outlineMove(.right, selection: ["run"], in: open) == .select("job"))
        #expect(PanelListRules.outlineMove(.right, selection: ["step"], in: open) == nil, "a leaf has nothing to open")
        #expect(PanelListRules.outlineMove(.right, selection: ["other"], in: open) == nil, "empty children = a leaf")
    }

    @Test func leftCollapsesThenGoesToTheParent() throws {
        let open = PanelListRules.outline(try Self.rows()) { _ in false }
        #expect(PanelListRules.outlineMove(.left, selection: ["job"], in: open) == .collapse("job"))
        #expect(PanelListRules.outlineMove(.left, selection: ["step"], in: open) == .select("job"))
        #expect(PanelListRules.outlineMove(.left, selection: ["job2"], in: open) == .select("run"))
        #expect(PanelListRules.outlineMove(.left, selection: ["leaf"], in: open) == nil, "a top leaf has no parent")
        let jobShut = PanelListRules.outline(try Self.rows()) { $0.id == "job" }
        #expect(PanelListRules.outlineMove(.left, selection: ["job"], in: jobShut) == .select("run"))
    }

    @Test func arrowsNeverSelectADisabledRow() throws {
        let rows = try PanelPresentationTests.decode([PanelRow].self, #"""
        [{"id":"run","title":"Run","disabled":true,"children":[{"id":"job","title":"Job"}]},
         {"id":"run2","title":"Run 2","children":[{"id":"off","title":"Off","disabled":true}]}]
        """#)
        let open = PanelListRules.outline(rows) { _ in false }
        #expect(PanelListRules.outlineMove(.left, selection: ["job"], in: open) == nil, "← went to a disabled parent")
        #expect(PanelListRules.outlineMove(.right, selection: ["run2"], in: open) == nil, "→ went to a disabled child")
        #expect(PanelListRules.outlineMove(.left, selection: ["run2"], in: open) == .collapse("run2"), "collapsing still works")
    }

    @Test func arrowsActOnlyOnOneVisibleSelectedRow() throws {
        let rows = try Self.rows()
        let open = PanelListRules.outline(rows) { _ in false }
        #expect(PanelListRules.outlineMove(.right, selection: [], in: open) == nil)
        #expect(PanelListRules.outlineMove(.right, selection: ["run", "leaf"], in: open) == nil)
        let shut = PanelListRules.outline(rows) { $0.id == "run" }
        #expect(PanelListRules.outlineMove(.left, selection: ["step"], in: shut) == nil, "a hidden row isn't drawn")
    }

    @Test func nestedRowsIndentOneStepPerLevelAndLayOutAtTheirOwnWidth() throws {
        let geometry = PanelGeometry.mac
        #expect(geometry.outlineInset(depth: 0) == 0)
        #expect(geometry.outlineInset(depth: 2) == 2 * geometry.outlineIndent)
        #expect(PanelGeometry.touch.outlineIndent > 0)
        let row = try PanelPresentationTests.decode(PanelRow.self, #"{"id":"r","title":"T"}"#)
        let width = geometry.inlineRowMinWidth + geometry.outlineIndent / 2
        #expect(PanelRowRoom(width: width, deepest: 2, geometry: geometry).layout(of: row, depth: 0) == .inline)
        #expect(PanelRowRoom(width: width, deepest: 2, geometry: geometry).layout(of: row, depth: 1) == .stacked)
        #expect(PanelRowRoom(width: width + geometry.outlineIndent, deepest: 2, geometry: geometry).layout(of: row, depth: 1) == .inline)
        #expect(PanelRowRoom(width: 0, deepest: 2, geometry: geometry).layout(of: row, depth: 0) == .stacked, "not measured yet")
    }

    @Test func aListIsAsDeepAsItsDeepestRow() throws {
        func deepest(_ rows: String) throws -> Int {
            PanelListRules.deepest(try PanelPresentationTests.decode(PanelList.self, #"{"sections":[{"id":"e","rows":[]},{"id":"s","rows":[\#(rows)]}]}"#))
        }
        #expect(try deepest("") == 0)
        #expect(try deepest(#"{"id":"a","title":"A","children":[]}"#) == 0)
        #expect(try deepest(#"{"id":"a","title":"A"},{"id":"b","title":"B","children":[{"id":"c","title":"C","children":[{"id":"d","title":"D"}]}]}"#) == 2)
    }

    /// Most steps of a resize change nothing for the rows (#1676), and their badges' bound is never short of the width.
    @Test func aRowsRoomChangesOnlyWhereItsLayoutMay() {
        let rooms = stride(from: 300.0, through: 1100, by: 4).map { (width: $0, room: PanelRowRoom(width: $0, geometry: .mac)) }
        #expect(zip(rooms, rooms.dropFirst()).count { $0.room != $1.room } <= 7)
        #expect(rooms.allSatisfy { $0.room.badgeWidth >= $0.width })
        #expect(PanelRowRoom(width: 0, geometry: .mac).badgeWidth == 0)
    }

    @Test func aNestedRowReadsItsLevelAndDisclosure() throws {
        let outline = PanelListRules.outline(try Self.rows()) { $0.id == "job" }
        #expect(PanelText.outlineValue(outline[0], selected: false) == "Expanded, level 1")
        #expect(PanelText.outlineValue(outline[1], selected: true) == "Selected, Collapsed, level 2")
        #expect(PanelText.outlineValue(outline[3], selected: true) == "Selected", "a top leaf reads as before")
        let job2 = try #require(outline.first { $0.id == "job2" })
        #expect(PanelText.outlineValue(job2, selected: false) == "level 2")
    }
}
