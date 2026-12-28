import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
import SwiftUI
@testable import PercolatorUI

/// Grid and board rules (#1421; spec `docs/internals/panels.md` Grid, Board): arrows, column counts, labels, the drag
/// payload.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelBoardPresentationTests {
    static func tiles(_ count: Int) throws -> [PanelTile] {
        let json = (0..<count).map { #"{"id":"t\#($0)","title":"T\#($0)"}"# }.joined(separator: ",")
        return try PanelPresentationTests.decode([PanelTile].self, "[\(json)]")
    }

    /// Columns a (a1, a2, a3), empty b, c (c1).
    static func board() throws -> PanelBoard {
        try PanelPresentationTests.decode(PanelBoard.self, #"""
        {"move":"mv","columns":[
          {"id":"a","title":"A","cards":[{"id":"a1","title":"1"},{"id":"a2","title":"2"},{"id":"a3","title":"3"}]},
          {"id":"b","title":"B","cards":[]},
          {"id":"c","title":"C","limit":0,"cards":[{"id":"c1","title":"1"}]}]}
        """#)
    }

    /// A lazy column (#1654) needs ids of their own; the daemon lets a repeat without a detail through.
    @Test func aCardIDRepeatedInAColumnDrawsOnce() throws {
        let column = try PanelPresentationTests.decode(PanelColumn.self, #"""
        {"id":"a","title":"A","cards":[{"id":"x","title":"1"},{"id":"y","title":"2"},{"id":"x","title":"3"}]}
        """#)
        #expect(PanelBoardRules.cardIDs(column) == ["x", "y"])
    }

    @Test func gridColumnsFollowTheWidthAndNeverDropBelowOne() {
        let geometry = PanelGeometry.mac
        #expect(PanelGridRules.columns(width: 0, geometry: geometry) == 1)
        #expect(PanelGridRules.columns(width: geometry.gridTileMinWidth, geometry: geometry) == 1)
        let three = geometry.gridTileMinWidth * 3 + geometry.gridSpacing * 2
        #expect(PanelGridRules.columns(width: three, geometry: geometry) == 3)
        #expect(PanelGridRules.columns(width: three - 1, geometry: geometry) == 2)
    }

    @Test func gridArrowsMoveByTileAndRowAndStopAtEdges() throws {
        let tiles = try Self.tiles(5)   // rows of 3: t0 t1 t2 / t3 t4
        #expect(PanelGridRules.next(from: nil, .down, in: tiles, columns: 3) == "t0")
        #expect(PanelGridRules.next(from: "gone", .down, in: tiles, columns: 3) == "t0")
        #expect(PanelGridRules.next(from: "t0", .right, in: tiles, columns: 3) == "t1")
        #expect(PanelGridRules.next(from: "t2", .right, in: tiles, columns: 3) == nil, "row end")
        #expect(PanelGridRules.next(from: "t3", .left, in: tiles, columns: 3) == nil, "row start")
        #expect(PanelGridRules.next(from: "t1", .down, in: tiles, columns: 3) == "t4")
        #expect(PanelGridRules.next(from: "t2", .down, in: tiles, columns: 3) == nil, "no tile below")
        #expect(PanelGridRules.next(from: "t4", .up, in: tiles, columns: 3) == "t1")
        #expect(PanelGridRules.next(from: "t0", .up, in: tiles, columns: 3) == nil)
        #expect(PanelGridRules.next(from: nil, .up, in: [], columns: 3) == nil)
    }

    @Test func boardArrowsWalkColumnsSkippingEmptyOnes() throws {
        let board = try Self.board()
        #expect(PanelBoardRules.next(from: nil, .right, in: board) == "a1")
        #expect(PanelBoardRules.next(from: "a1", .down, in: board) == "a2")
        #expect(PanelBoardRules.next(from: "a3", .down, in: board) == nil)
        #expect(PanelBoardRules.next(from: "a1", .up, in: board) == nil)
        #expect(PanelBoardRules.next(from: "a3", .right, in: board) == "c1", "skips empty b, clamps to the last card")
        #expect(PanelBoardRules.next(from: "c1", .left, in: board) == "a1")
        #expect(PanelBoardRules.next(from: "c1", .right, in: board) == nil)
    }

    @Test func aColumnCountShowsItsLimitAndWhenItIsPast() throws {
        let columns = try Self.board().columns
        #expect(PanelBoardRules.count(columns[0]) == ("3", false))
        #expect(PanelBoardRules.count(columns[2]) == ("1/0", true))
        let atLimit = try PanelPresentationTests.decode(PanelColumn.self, #"{"id":"x","title":"X","limit":1,"cards":[{"id":"x1","title":"1"}]}"#)
        #expect(PanelBoardRules.count(atLimit) == ("1/1", false))
    }

    @Test func aTileReadsItsPartsAndItsFirstEnabledAction() throws {
        let tile = try PanelPresentationTests.decode(PanelTile.self, #"""
        {"id":"t","title":"Fix","subtitle":"#12","badges":[{"text":"bug"}],"accessories":[{"kind":"text","value":"Ann"}],
         "actions":[{"title":"Off","disabled":true,"action":{"verb":"copy","text":"x"}},{"title":"Open","action":{"verb":"open.url","url":"https://x"}}]}
        """#)
        #expect(PanelBoardRules.label(tile, now: .now) == "Fix, #12, bug, Ann")
        #expect(PanelBoardRules.primaryAction(of: tile)?.index == 1)
        var disabled = tile
        disabled.disabled = true
        #expect(PanelBoardRules.primaryAction(of: disabled) == nil)
    }

    @Test func arrowKeysMapAndOtherKeysDont() {
        #expect(PanelArrow(KeyEquivalent.upArrow) == .up)
        #expect(PanelArrow(KeyEquivalent.downArrow) == .down)
        #expect(PanelArrow(KeyEquivalent.leftArrow) == .left)
        #expect(PanelArrow(KeyEquivalent.rightArrow) == .right)
        #expect(PanelArrow(KeyEquivalent.return) == nil)
    }

    // MARK: - Touch (#1423)

    @Test func aTouchBoardPagesAtCompactWidthAndShowsColumnsAtRegular() {
        #expect(PanelGeometry.touch.boardLayout(compact: true) == .pages)
        #expect(PanelGeometry.touch.boardLayout(compact: false) == .columns)
        #expect(PanelGeometry.touch.boardColumnWidth > 0, "an iPad's columns need a width")
        #expect(PanelGeometry.mac.boardLayout(compact: true) == .columns, "the Mac never pages")
        #expect(PanelGeometry.mac.boardLayout(compact: false) == .columns)
    }

    @Test func theColumnPickerIsSegmentedUpToFourColumnsThenAMenu() {
        #expect(PanelBoardPages.picker(columns: 1) == .segmented)
        #expect(PanelBoardPages.picker(columns: 4) == .segmented)
        #expect(PanelBoardPages.picker(columns: 5) == .menu)
    }

    @Test func theShownPageKeepsItsColumnAcrossTreesElseTheNearestOne() throws {
        let board = try Self.board()   // a, b, c
        #expect(PanelBoardPages.page(nil, at: nil, in: board) == "a", "no page yet: the first column")
        #expect(PanelBoardPages.page("c", at: 2, in: board) == "c")
        #expect(PanelBoardPages.page("c", at: 0, in: board) == "c", "kept by id when it moved")
        #expect(PanelBoardPages.page("gone", at: 1, in: board) == "b", "gone: the column now at its place")
        #expect(PanelBoardPages.page("gone", at: 9, in: board) == "c", "gone past the end: the last column")
        #expect(PanelBoardPages.page("gone", at: nil, in: board) == "a")
        let empty = try PanelPresentationTests.decode(PanelBoard.self, #"{"columns":[]}"#)
        #expect(PanelBoardPages.page("a", at: 0, in: empty) == nil)
    }

    @Test func aTouchTapOnATileOrCardRunsItsFirstEnabledActionElseNothing() throws {
        let tile = try PanelPresentationTests.decode(PanelTile.self, #"""
        {"id":"t","title":"Fix","actions":[{"title":"Off","disabled":true,"action":{"verb":"copy","text":"x"}},
          {"title":"Open","action":{"verb":"open.url","url":"https://x"}}]}
        """#)
        #expect(PanelBoardRules.tap(on: tile, isCard: true) == .run(index: 1))
        #expect(PanelBoardRules.tap(on: tile, isCard: false) == .run(index: 1))
        var disabled = tile
        disabled.disabled = true
        #expect(PanelBoardRules.tap(on: disabled, isCard: true) == PanelRowTap.none)
        let plain = try PanelPresentationTests.decode(PanelTile.self, #"{"id":"p","title":"Plain"}"#)
        #expect(PanelBoardRules.tap(on: plain, isCard: true) == .select, "nothing to run: a tap only selects")
    }

    /// #1566: a card with a detail shows it, as a row does; a grid tile has none.
    @Test func aTapOnACardWithADetailShowsItInsteadOfRunningItsAction() throws {
        for detail in [#""detail":{"kind":"loading"}"#, #""lazyDetail":true"#] {
            let card = try PanelPresentationTests.decode(
                PanelTile.self, #"{"id":"c","title":"C",\#(detail),"actions":[{"title":"Open","action":{"verb":"refresh"}}]}"#)
            #expect(PanelBoardRules.hasDetail(card: card))
            #expect(PanelBoardRules.tap(on: card, isCard: true) == .select)
            #expect(PanelBoardRules.tap(on: card, isCard: false) == .run(index: 0))
            var disabled = card
            disabled.disabled = true
            #expect(PanelBoardRules.tap(on: disabled, isCard: true) == PanelRowTap.none)
        }
        let plain = try PanelPresentationTests.decode(PanelTile.self, #"{"id":"p","title":"P","lazyDetail":false}"#)
        #expect(!PanelBoardRules.hasDetail(card: plain))
    }

    /// #1566: Space closes one card's detail; a click on it or another selection opens it again.
    @Test func aClosedDetailOpensOnAClickOrAnotherSelection() {
        var closed = PanelClosedDetail()
        #expect(!closed.hides("a"))
        closed.toggle("a")
        #expect(closed.hides("a") && !closed.hides("b"))
        closed.toggle("a")
        #expect(!closed.hides("a"))
        closed.toggle("a")
        closed.selectionChanged(to: ["a"])
        #expect(closed.hides("a"), "a redraw that keeps the selection keeps it closed")
        closed.clicked()
        #expect(!closed.hides("a"))
        closed.toggle("a")
        closed.selectionChanged(to: ["b"])
        #expect(!closed.hides("a"))
    }

    /// Where a detail takes the board's place an arrow only selects, so the next arrow still reaches the board.
    @Test func anArrowOpensADetailOnlyWhereTheBoardStays() {
        for (placement, hides) in [(PanelDetailPlacement.beside, false), (.below, false), (.pushed, true)] {
            var closed = PanelClosedDetail()
            closed.toggle("a")
            closed.arrow(to: "b", placement: placement)
            closed.selectionChanged(to: ["b"])
            #expect(closed.hides("b") == hides)
            #expect(!closed.hides("a"))
        }
    }

    /// A board beside its card's detail still shows a whole column, at the narrowest split.
    @Test(arguments: [PanelGeometry.mac, .touch]) func aSplitBoardKeepsAWholeColumn(geometry: PanelGeometry) {
        #expect(PanelListRules.detailPlacement(width: geometry.detailSplitMinWidth, geometry: geometry) == .beside)
        #expect(geometry.detailSplitMinWidth - geometry.boardDetailWidth >= geometry.boardColumnWidth + 2 * geometry.boardColumnSpacing)
    }

    @Test func aDropTakesOnlyThisTabsCards() {
        let items = [PanelCardDrag(tab: "h:pn", card: "a1"), PanelCardDrag(tab: "h:other", card: "x"), PanelCardDrag(tab: "h:pn", card: "c1")]
        #expect(PanelBoardDrop.cards(items, tab: "h:pn") == ["a1", "c1"])
        #expect(PanelBoardDrop.cards([], tab: "h:pn").isEmpty)
    }

    @Test func theCardPayloadRoundTripsWithItsTab() throws {
        let payload = PanelCardDrag(tab: "h:pn", card: "a1")
        let data = try JSONEncoder().encode(payload)
        #expect(try JSONDecoder().decode(PanelCardDrag.self, from: data) == payload)
        #expect(PanelIDs.card("a1") == "panel-card-a1")
        #expect(PanelIDs.column("a") == "panel-column-a")
        #expect(PanelIDs.tile("t") == "panel-tile-t")
    }
}
