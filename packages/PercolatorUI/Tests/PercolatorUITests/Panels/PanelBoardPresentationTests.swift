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

    @Test func theCardPayloadRoundTripsWithItsTab() throws {
        let payload = PanelCardDrag(tab: "h:pn", card: "a1")
        let data = try JSONEncoder().encode(payload)
        #expect(try JSONDecoder().decode(PanelCardDrag.self, from: data) == payload)
        #expect(PanelIDs.card("a1") == "panel-card-a1")
        #expect(PanelIDs.column("a") == "panel-column-a")
        #expect(PanelIDs.tile("t") == "panel-tile-t")
    }
}
