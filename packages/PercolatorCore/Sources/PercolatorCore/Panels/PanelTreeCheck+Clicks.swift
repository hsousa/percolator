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
        case .detail(let row), .reloadDetail(let row): return found.lazyRows.contains(row)
        case .pick: return false
        case .link: return found.markdown
        }
    }

    /// The author's mistakes about `capabilities` (#1478) and `context` (#1479), for `panel.check` and the last run: names
    /// this Percolator has no verb or context field for, then each verb a click in `tree` (or its `then`) would run that the manifest doesn't declare, by name.
    static func capabilityWarnings(_ tree: PanelTree, manifest: PanelManifest) -> [String] {
        var found = Clickable()
        found.add(tree)
        var verbs = found.actions.union(found.submits.map(\.verb)).union(found.checks.map(\.verb))
        if let then = tree.then { verbs.insert(then) }
        let allowed = manifest.allowed
        let undeclared = Set(verbs.compactMap { PanelCommand.Verb(rawValue: $0.verb) }.filter { $0.needsCapability && !allowed.contains($0) })
        return manifest.unknownCapabilities.map { "panel.json's capabilities names \($0), which this Percolator has no verb for" }
            + manifest.unknownContext.map { "panel.json's context names \($0), which this Percolator doesn't provide" }
            + undeclared.map(\.rawValue).sorted().map { "The tree runs \($0), which panel.json's capabilities doesn't declare: clicking it fails" }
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
    /// Rows and cards with a lazy detail.
    var lazyRows: Set<String> = []
    /// A detail draws Markdown (#1659), whose links can be clicked. Which ones it holds is for the client's parser.
    var markdown = false

    mutating func add(_ tree: PanelTree) {
        for button in tree.toolbarButtons { add(button) }
        add(tree.body)
    }

    mutating func add(_ node: PanelNode) {
        switch node {
        case .list(let list):
            for header in list.header ?? [] { add(header) }
            // A disabled row's actions and check are hidden; its detail (inline or lazy) still shows.
            for row in list.allRows {
                if let detail = row.detail { add(detail) }
                if row.lazyDetail == true { lazyRows.insert(row.id) }
                guard row.disabled != true else { continue }
                add(row.actions)
                if let check = row.check { checks.insert(Check(row: row.id, verb: check.action)) }
            }
        case .table(let table):
            add(.list(table.list))
            for row in table.list.allRows where row.disabled != true { add((row.cells ?? [:]).values.compactMap(\.action)) }
        case .form(let form):
            add(form)
        case .grid(let grid):
            for tile in grid.tiles where tile.disabled != true { add(tile.actions) }
        case .board(let board):
            for column in board.columns {
                // As rows: a disabled card's detail (inline or lazy) still shows.
                for card in column.cards {
                    if let detail = card.detail { add(detail) }
                    if card.lazyDetail == true { lazyRows.insert(card.id) }
                    if card.disabled != true { add(card.actions) }
                }
            }
            if let move = board.move {
                moves.insert(move)
                cards.formUnion(board.columns.flatMap(\.cards).map(\.id))
                dropTargets.formUnion(board.columns.filter { $0.droppable != false }.map(\.id))
            }
        case .detail(let detail):
            add(detail.actions)
            if detail.markdown == true, detail.text?.isEmpty == false { markdown = true }
            let entries = (detail.sections ?? []).flatMap(\.entries)
            if entries.contains(where: { $0.markdown == true && $0.text?.isEmpty == false }) { markdown = true }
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
