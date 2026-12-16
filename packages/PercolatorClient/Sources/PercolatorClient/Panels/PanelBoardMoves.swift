import PercolatorProtocol

/// Board card moves (#1421, spec `docs/internals/panels.md` Board), pure: which move a drop, a keyboard move or "Move
/// to…" makes, and the board as shown with moves waiting on top of the tree's. A move's `index` is the card's position in
/// `to` once it has left its own column (so a reorder within a column counts without the card).
public enum PanelBoardMoves {
    public enum Direction: Sendable { case previous, next }

    /// The move that puts `card` into `column` before the card `before` (nil or not in that column: at its end); nil when
    /// cards don't move, the card or column is missing, the card is disabled, the column refuses drops, or nothing would
    /// change (dropped on itself or its own slot).
    public static func move(card: String, to column: String, before: String?, in board: PanelBoard) -> PanelMove? {
        guard let callback = board.move,
              let from = board.columns.first(where: { $0.cards.contains { $0.id == card } }),
              let to = board.columns.first(where: { $0.id == column }), to.droppable != false,
              from.cards.first(where: { $0.id == card })?.disabled != true else { return nil }
        // Dropped on itself: it stays.
        guard before != card else { return nil }
        let rest = to.cards.filter { $0.id != card }
        let index = before.flatMap { id in rest.firstIndex { $0.id == id } } ?? rest.count
        if from.id == to.id, from.cards.firstIndex(where: { $0.id == card }) == index { return nil }
        return PanelMove(callback: callback, card: card, from: from.id, to: to.id, index: index)
    }

    /// The nearest droppable column beside the card's, in `direction` (⌥⌘←/→).
    public static func adjacentColumn(of card: String, _ direction: Direction, in board: PanelBoard) -> String? {
        guard let at = board.columns.firstIndex(where: { $0.cards.contains { $0.id == card } }) else { return nil }
        let others = direction == .next ? Array(board.columns[(at + 1)...]) : board.columns[..<at].reversed()
        return others.first { $0.droppable != false }?.id
    }

    /// The columns "Move to…" offers the card: every droppable column but its own.
    public static func targets(of card: String, in board: PanelBoard) -> [PanelColumn] {
        board.columns.filter { column in column.droppable != false && !column.cards.contains { $0.id == card } }
    }

    /// The board with `moves` applied in order. A move whose card or column the board no longer has is skipped; the card
    /// is taken from wherever it is now, and the index is capped at the column's end.
    public static func applying(_ moves: [PanelMove], to board: PanelBoard) -> PanelBoard {
        var board = board
        for move in moves {
            guard let to = board.columns.firstIndex(where: { $0.id == move.to }),
                  let from = board.columns.firstIndex(where: { $0.cards.contains { $0.id == move.card } }),
                  let at = board.columns[from].cards.firstIndex(where: { $0.id == move.card }) else { continue }
            let card = board.columns[from].cards.remove(at: at)
            let index = min(max(move.index, 0), board.columns[to].cards.count)
            board.columns[to].cards.insert(card, at: index)
        }
        return board
    }
}
