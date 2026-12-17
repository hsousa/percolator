import Foundation
import PercolatorProtocol

extension PanelTreeCheck {
    /// Whether `tree` shows what `input` says the person clicked (#1424): a click runs only a verb the tab's last good tree
    /// carries, so a stale click or a client's made-up verb never runs. A pick is never in a tree (`PanelService` checks it).
    static func carries(_ input: PanelUserInput, in tree: PanelTree) -> Bool {
        var found = Clickable()
        found.add(tree)
        switch input {
        case .action(let verb, _): return found.actions.contains(verb)
        case .submit(let form, let verb, _): return found.submits.contains(Clickable.Submit(form: form, verb: verb))
        case .check(let row, _, let verb): return found.checks.contains(Clickable.Check(row: row, verb: verb))
        case .move(let move):
            return found.moves.contains(move.callback) && found.cards.contains(move.card) && found.dropTargets.contains(move.to)
        case .detail(let row): return found.lazyRows.contains(row)
        case .pick: return false
        }
    }
}

/// Everything a tree lets a person click.
private struct Clickable {
    struct Submit: Hashable { let form: String; let verb: PanelVerb }
    struct Check: Hashable { let row: String; let verb: PanelVerb }

    var actions: Set<PanelVerb> = []
    var submits: Set<Submit> = []
    var checks: Set<Check> = []
    var moves: Set<String> = []
    var cards: Set<String> = []
    var dropTargets: Set<String> = []
    var lazyRows: Set<String> = []

    mutating func add(_ tree: PanelTree) {
        for case .button(let button) in tree.toolbar ?? [] { add(button) }
        add(tree.body)
    }

    mutating func add(_ node: PanelNode) {
        switch node {
        case .list(let list):
            for header in list.header ?? [] { add(header) }
            // A disabled row's actions and check are hidden; its detail (inline or lazy) still shows.
            for row in list.sections.flatMap(\.rows) {
                if let detail = row.detail { add(detail) }
                if row.lazyDetail == true { lazyRows.insert(row.id) }
                guard row.disabled != true else { continue }
                add(row.actions)
                if let check = row.check { checks.insert(Check(row: row.id, verb: check.action)) }
            }
        case .form(let form):
            add(form)
        case .grid(let grid):
            for tile in grid.tiles where tile.disabled != true { add(tile.actions) }
        case .board(let board):
            for column in board.columns {
                for card in column.cards where card.disabled != true { add(card.actions) }
            }
            if let move = board.move {
                moves.insert(move)
                cards.formUnion(board.columns.flatMap(\.cards).map(\.id))
                dropTargets.formUnion(board.columns.filter { $0.droppable != false }.map(\.id))
            }
        case .detail(let detail):
            add(detail.actions)
        case .empty(let empty):
            if let action = empty.action { add(action) }
        case .loading, .error, .unknown:
            break
        }
    }

    mutating func add(_ actions: [PanelAction]?) {
        for action in actions ?? [] { add(action) }
    }

    /// A disabled button can't be clicked.
    mutating func add(_ action: PanelAction) {
        guard action.disabled != true else { return }
        if let verb = action.action { actions.insert(verb) }
        if let form = action.form { add(form) }
    }

    mutating func add(_ form: PanelForm) {
        guard form.submit.disabled != true, let verb = form.submit.action else { return }
        submits.insert(Submit(form: form.id, verb: verb))
    }
}
