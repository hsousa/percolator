import PercolatorProtocol

/// Grid and board (#1421, spec `docs/internals/panels.md` Grid, Board). A card move shows at once (the board as shown =
/// the tree's with waiting moves on top), sends the board's `move` callback under the person's drag, key or menu, snaps
/// back with the act's error when it fails, and after it answers waits for the next newer tree (or the run's end) to
/// decide where the card is; one that already came while the act ran decides at once. One move per card at a time.
extension PanelTabModel {
    public var grid: PanelGrid? {
        guard case .grid(let grid)? = tree?.body else { return nil }
        return grid
    }

    /// The board as shown: the tree's, with moves still waiting on top.
    public var board: PanelBoard? {
        guard case .board(let board)? = tree?.body else { return nil }
        return pendingMoves.isEmpty ? board : PanelBoardMoves.applying(pendingMoves.map(\.move), to: board)
    }

    /// Ids a selection may hold: rows, tiles and cards in the tree.
    var selectableIDs: Set<String> {
        if let list = tree?.body.rowList { return Set(list.allRows.map(\.id)) }
        return switch tree?.body {
        case .grid(let grid)?: Set(grid.tiles.map(\.id))
        case .board(let board)?: Set(board.columns.flatMap { $0.cards.map(\.id) })
        default: []
        }
    }

    public func isMoving(card: String) -> Bool { pendingMoves.contains { $0.card == card && $0.inFlight } }

    /// A drop: `card` into `column` before the card `before` (nil: at its end). False when refused (no `move` callback,
    /// locked column, disabled card, a move of it in flight, or nothing changes).
    @discardableResult
    public func moveCard(_ card: String, to column: String, before: String? = nil) -> Bool {
        guard !isMoving(card: card), let board,
              let move = PanelBoardMoves.move(card: card, to: column, before: before, in: board) else { return false }
        nextMoveID += 1
        let id = nextMoveID
        let settlesAtSend = viewSettles
        pendingMoves.append(PendingMove(id: id, move: move, inFlight: true))
        send(.move(move), key: Self.cardKey(move.card)) { [weak self] error in
            guard let self, let at = self.pendingMoves.firstIndex(where: { $0.id == id }) else { return }
            if let error {
                self.pendingMoves.remove(at: at)
                self.actionError = Self.message(error)
            } else if self.viewSettles != settlesAtSend, self.view?.running != true {
                // The run's tree (or its end) overtook this answer: the tree already decided.
                self.pendingMoves.remove(at: at)
            } else {
                self.pendingMoves[at].inFlight = false
            }
        }
        return true
    }

    /// ⌥⌘←/→: the card to the end of the nearest droppable column that way.
    @discardableResult
    public func moveCard(_ card: String, _ direction: PanelBoardMoves.Direction) -> Bool {
        guard let board, let column = PanelBoardMoves.adjacentColumn(of: card, direction, in: board) else { return false }
        return moveCard(card, to: column)
    }

    /// Whether the card may move now: the board has a `move` callback, the card is there, enabled and not moving.
    public func canMove(card: String) -> Bool {
        guard let board, board.move != nil, !isMoving(card: card),
              let tile = board.columns.lazy.flatMap(\.cards).first(where: { $0.id == card }) else { return false }
        return tile.disabled != true
    }

    /// The columns the card's "Move to…" menu offers (none when it can't move).
    public func moveTargets(of card: String) -> [PanelColumn] {
        guard canMove(card: card), let board else { return [] }
        return PanelBoardMoves.targets(of: card, in: board)
    }

    /// A new tree or a run's end: answered moves are the tree's to show now.
    func settleMoves() {
        pendingMoves.removeAll { !$0.inFlight }
    }
}

/// A card move shown before the program's tree has it.
struct PendingMove: Equatable {
    let id: Int
    let move: PanelMove
    var inFlight: Bool

    var card: String { move.card }
}
