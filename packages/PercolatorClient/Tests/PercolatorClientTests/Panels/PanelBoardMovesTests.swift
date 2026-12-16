import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `PanelBoardMoves` (#1421): which move a drop or key makes, and the board as shown with moves waiting on top.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelBoardMovesTests {
    /// Columns todo (a, b, c), doing (d), locked done (e, disabled f), empty later; the board's move callback `mv`.
    static func board(move: String? = #""move":"mv","#) throws -> PanelBoard {
        let tree = try PanelTabModelTests.tree(#"""
        {"panelAPI":1,"body":{"kind":"board",\#(move ?? "")"columns":[
          {"id":"todo","title":"To do","cards":[{"id":"a","title":"A"},{"id":"b","title":"B"},{"id":"c","title":"C"}]},
          {"id":"doing","title":"Doing","cards":[{"id":"d","title":"D"}]},
          {"id":"done","title":"Done","droppable":false,"cards":[{"id":"e","title":"E"},{"id":"f","title":"F","disabled":true}]},
          {"id":"later","title":"Later","cards":[]}]}}
        """#)
        guard case .board(let board) = tree.body else { throw CancellationError() }
        return board
    }

    static func cards(_ board: PanelBoard) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: board.columns.map { ($0.id, $0.cards.map(\.id)) })
    }

    @Test func aDropBetweenCardsOrAtTheEndCountsTheIndexWithoutTheCard() throws {
        let board = try Self.board()
        #expect(PanelBoardMoves.move(card: "a", to: "doing", before: "d", in: board)
            == PanelMove(callback: "mv", card: "a", from: "todo", to: "doing", index: 0))
        #expect(PanelBoardMoves.move(card: "a", to: "doing", before: nil, in: board)?.index == 1)
        #expect(PanelBoardMoves.move(card: "a", to: "later", before: nil, in: board)?.index == 0)
        // Within a column: a before c lands at 1 among (b, c); an unknown `before` means the end.
        #expect(PanelBoardMoves.move(card: "a", to: "todo", before: "c", in: board)
            == PanelMove(callback: "mv", card: "a", from: "todo", to: "todo", index: 1))
        #expect(PanelBoardMoves.move(card: "a", to: "todo", before: "zz", in: board)?.index == 2)
    }

    @Test func refusedMovesMakeNothing() throws {
        let board = try Self.board()
        #expect(PanelBoardMoves.move(card: "a", to: "todo", before: "b", in: board) == nil, "no change")
        #expect(PanelBoardMoves.move(card: "c", to: "todo", before: nil, in: board) == nil, "no change at the end")
        #expect(PanelBoardMoves.move(card: "a", to: "todo", before: "a", in: board) == nil, "dropped on itself")
        #expect(PanelBoardMoves.move(card: "b", to: "todo", before: "b", in: board) == nil, "dropped on itself mid-column")
        #expect(PanelBoardMoves.move(card: "a", to: "done", before: nil, in: board) == nil, "locked column")
        #expect(PanelBoardMoves.move(card: "f", to: "todo", before: nil, in: board) == nil, "disabled card")
        #expect(PanelBoardMoves.move(card: "zz", to: "todo", before: nil, in: board) == nil, "missing card")
        #expect(PanelBoardMoves.move(card: "a", to: "zz", before: nil, in: board) == nil, "missing column")
        #expect(PanelBoardMoves.move(card: "a", to: "doing", before: nil, in: try Self.board(move: nil)) == nil, "no callback")
    }

    @Test func theAdjacentColumnSkipsLockedOnesAndTheEdgesHaveNone() throws {
        let board = try Self.board()
        #expect(PanelBoardMoves.adjacentColumn(of: "d", .next, in: board) == "later")
        #expect(PanelBoardMoves.adjacentColumn(of: "d", .previous, in: board) == "todo")
        #expect(PanelBoardMoves.adjacentColumn(of: "a", .previous, in: board) == nil)
        #expect(PanelBoardMoves.adjacentColumn(of: "e", .next, in: board) == "later")
        #expect(PanelBoardMoves.adjacentColumn(of: "zz", .next, in: board) == nil)
        #expect(PanelBoardMoves.targets(of: "a", in: board).map(\.id) == ["doing", "later"])
    }

    @Test func movesApplyInOrderAndSkipWhatTheBoardLost() throws {
        let board = try Self.board()
        let moves = [
            PanelMove(callback: "mv", card: "a", from: "todo", to: "doing", index: 0),
            PanelMove(callback: "mv", card: "a", from: "doing", to: "later", index: 9),
            PanelMove(callback: "mv", card: "gone", from: "todo", to: "later", index: 0),
            PanelMove(callback: "mv", card: "b", from: "todo", to: "gone", index: 0),
            PanelMove(callback: "mv", card: "c", from: "todo", to: "todo", index: 0),
        ]
        let shown = Self.cards(PanelBoardMoves.applying(moves, to: board))
        #expect(shown == ["todo": ["c", "b"], "doing": ["d"], "done": ["e", "f"], "later": ["a"]])
    }
}
