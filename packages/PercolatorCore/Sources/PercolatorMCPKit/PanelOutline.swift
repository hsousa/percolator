import Foundation
import PercolatorProtocol

/// A panel view tree as indented text for the panel tools (#1426): one line per node, toolbar item, row, field, tile,
/// card and action, two spaces per level. A printed `then` isn't in it: `panel_check` names it apart, as not run. Every string comes from the panel's program, so each is one sanitized, capped
/// line (`SimulatorFormat.sanitized`): nothing it prints can start a line of its own. Capped at `maxLines`.
enum PanelOutline {
    static let maxLines = 400
    /// Longest text shown of any one string.
    static let maxText = 200

    static func lines(_ tree: PanelTree) -> [String] {
        var out = Builder()
        out.add(0, "panelAPI \(tree.panelAPI)")
        if let badge = tree.badge { out.add(0, "badge \(badgeText(badge))") }
        if let toolbar = tree.toolbar, !toolbar.isEmpty {
            out.add(0, "toolbar")
            for item in toolbar { toolbarItem(item, depth: 1, into: &out) }
        }
        node(tree.body, depth: 0, into: &out)
        return out.finished
    }

    // MARK: Nodes

    private static func node(_ node: PanelNode, depth: Int, into out: inout Builder) {
        switch node {
        case .list(let list):
            out.add(depth, "list" + (list.selection.map { " (selection \($0.rawValue))" } ?? ""))
            rows(list, columns: [], depth: depth, into: &out)
        case .table(let table):
            out.add(depth, "table \(quoted(table.id))" + (table.list.selection.map { " (selection \($0.rawValue))" } ?? "")
                + (table.sort.map { " sorted by " + $0.map { quoted($0.column) + ($0.descending == true ? " descending" : "") }.joined(separator: ", ") } ?? ""))
            for column in table.columns {
                out.add(depth + 1, "column \(quoted(column.id)) \(quoted(column.title))" + (column.width.map { " \($0.rawValue)" } ?? "")
                    + (column.sortable == true ? " sortable" : "") + (column.hidden == true ? " hidden" : ""))
            }
            rows(table.list, columns: table.columns.map(\.id), depth: depth, into: &out)
        case .detail(let detail):
            out.add(depth, "detail" + (detail.title.map { " \(quoted($0))" } ?? "") + (detail.subtitle.map { " - \(quoted($0))" } ?? ""))
            for field in detail.fields ?? [] { out.add(depth + 1, "\(quoted(field.label)): \(quoted(field.value))") }
            if let text = detail.text { out.add(depth + 1, "text \(quoted(text))") }
            actions(detail.actions, depth: depth + 1, into: &out)
            for section in detail.sections ?? [] { self.section(section, depth: depth + 1, into: &out) }
        case .form(let form):
            self.form(form, depth: depth, into: &out)
        case .grid(let grid):
            out.add(depth, "grid (\(count(grid.tiles.count, "tile")))")
            for tile in grid.tiles { self.tile(tile, kind: "tile", depth: depth + 1, into: &out) }
        case .board(let board):
            out.add(depth, "board" + (board.move.map { " (move callback \(quoted($0)))" } ?? ""))
            for column in board.columns {
                out.add(depth + 1, "column \(quoted(column.id)) \(quoted(column.title)) (\(count(column.cards.count, "card")))"
                    + (column.cards.isEmpty ? empty(column.emptyText) : ""))
                for card in column.cards { tile(card, kind: "card", depth: depth + 2, into: &out) }
            }
        case .empty(let empty):
            out.add(depth, "empty \(quoted(empty.title))" + (empty.message.map { " - \(quoted($0))" } ?? ""))
            if let action = empty.action { self.action(action, depth: depth + 1, into: &out) }
        case .loading(let loading):
            out.add(depth, "loading" + (loading.title.map { " \(quoted($0))" } ?? ""))
        case .error(let error):
            out.add(depth, "error \(quoted(error.title))" + (error.message.map { " - \(quoted($0))" } ?? "") + (error.retry == true ? " (retry)" : ""))
        case .unknown(let kind, _):
            out.add(depth, "unknown node \(quoted(kind))")
        }
    }

    /// A list's or a table's header nodes and sections.
    private static func rows(_ list: PanelList, columns: [String], depth: Int, into out: inout Builder) {
        for header in list.header ?? [] { node(header, depth: depth + 1, into: &out) }
        for section in list.sections {
            out.add(depth + 1, "section \(quoted(section.id))" + (section.title.map { " \(quoted($0))" } ?? "")
                + (section.collapsed == true ? " collapsed" : "") + (section.rows.isEmpty ? empty(section.emptyText) : ""))
            for row in section.rows { self.row(row, columns: columns, depth: depth + 2, into: &out) }
            if let footer = section.footer { out.add(depth + 2, "footer \(quoted(footer))") }
        }
    }

    private static func section(_ section: PanelDetailSection, depth: Int, into out: inout Builder) {
        out.add(depth, "section \(quoted(section.id))" + (section.title.map { " \(quoted($0))" } ?? "")
            + (section.entries.isEmpty ? empty(nil) : ""))
        if let note = section.note { out.add(depth + 1, "note \(quoted(note))") }
        for entry in section.entries {
            out.add(depth + 1, "entry \(quoted(entry.id)) \(quoted(entry.title))"
                + decorations(entry.badges, entry.date.map { [.date($0)] }))
            if let text = entry.text { out.add(depth + 2, "text \(quoted(text))") }
        }
    }

    private static func row(_ row: PanelRow, columns: [String], depth: Int, into out: inout Builder) {
        var line = "row \(quoted(row.id)) \(quoted(row.title))"
        if let subtitle = row.subtitle { line += " - \(quoted(subtitle))" }
        if let check = row.check { line += check.value ? " [x]" : " [ ]" }
        if row.disabled == true { line += " disabled" }
        line += decorations(row.badges, row.accessories)
        if row.lazyDetail == true { line += " (lazy detail)" }
        if row.collapsed == true, !(row.children ?? []).isEmpty { line += " collapsed" }
        out.add(depth, line)
        if let body = row.body { out.add(depth + 1, "body \(quoted(body))") }
        for column in columns {
            guard let cell = row.cells?[column] else { continue }
            out.add(depth + 1, "cell \(quoted(column))" + decorations(cell.badges, cell.value.map { [$0] }, valueFirst: true))
            if let action = cell.action { self.action(action, depth: depth + 2, into: &out) }
        }
        if let check = row.check { out.add(depth + 1, "on check \(verb(check.action))") }
        actions(row.actions, depth: depth + 1, into: &out)
        if let detail = row.detail {
            out.add(depth + 1, "detail:")
            node(detail, depth: depth + 2, into: &out)
        }
        // Nested rows (#1436) one level under their parent's own lines.
        for child in row.children ?? [] { self.row(child, columns: columns, depth: depth + 1, into: &out) }
    }

    private static func tile(_ tile: PanelTile, kind: String, depth: Int, into out: inout Builder) {
        let isCard = kind == "card"
        out.add(depth, "\(kind) \(quoted(tile.id)) \(quoted(tile.title))" + (tile.subtitle.map { " - \(quoted($0))" } ?? "")
            + (tile.disabled == true ? " disabled" : "") + decorations(tile.badges, tile.accessories)
            + (isCard && tile.lazyDetail == true ? " (lazy detail)" : ""))
        actions(tile.actions, depth: depth + 1, into: &out)
        // Only cards have details: a grid tile's is never drawn.
        if isCard, let detail = tile.detail {
            out.add(depth + 1, "detail:")
            node(detail, depth: depth + 2, into: &out)
        }
    }

    private static func form(_ form: PanelForm, depth: Int, into out: inout Builder) {
        out.add(depth, "form \(quoted(form.id))" + (form.title.map { " \(quoted($0))" } ?? ""))
        for field in form.fields {
            switch field {
            case .input(let input):
                var line = "\(input.kind.rawValue) \(quoted(input.id)) \(quoted(input.label))"
                if input.required == true { line += " required" }
                if input.disabled == true { line += " disabled" }
                if let value = input.value, value != .null { line += " = \(json(value))" }
                if let options = input.options, !options.isEmpty { line += " options " + options.map { quoted($0.value) }.joined(separator: ", ") }
                if let error = input.error { line += " error \(quoted(error))" }
                out.add(depth + 1, line)
            case .unknown(let kind, _):
                out.add(depth + 1, "unknown field \(quoted(kind))")
            }
        }
        action(form.submit, depth: depth + 1, into: &out, label: "submit")
        if let cancel = form.cancel { out.add(depth + 1, "cancel \(quoted(cancel.title))") }
    }

    private static func toolbarItem(_ item: PanelToolbarItem, depth: Int, into out: inout Builder) {
        switch item {
        case .segmented(let choice), .picker(let choice):
            let options = choice.options.map { quoted($0.value) }.joined(separator: ", ")
            out.add(depth, "\(item.kind) \(quoted(choice.id))" + (choice.value.map { " = \(quoted($0))" } ?? "") + " of \(options)")
        case .search(let search):
            out.add(depth, "search \(quoted(search.id))" + (search.value.map { " = \(quoted($0))" } ?? ""))
        case .toggle(let toggle):
            out.add(depth, "toggle \(quoted(toggle.id)) \(quoted(toggle.title)) = \(toggle.value)")
        case .button(let button):
            action(button, depth: depth, into: &out)
        case .menu(let menu):
            out.add(depth, "menu \(quoted(menu.id)) \(quoted(menu.title))")
            for item in menu.items { toolbarItem(item, depth: depth + 1, into: &out) }
        case .spacer:
            out.add(depth, "spacer (what follows sits at the trailing edge)")
        case .unknown(let kind, _):
            out.add(depth, "unknown toolbar item \(quoted(kind))")
        }
    }

    // MARK: Pieces

    private static func actions(_ actions: [PanelAction]?, depth: Int, into out: inout Builder) {
        for action in actions ?? [] { self.action(action, depth: depth, into: &out) }
    }

    private static func action(_ action: PanelAction, depth: Int, into out: inout Builder, label: String = "action") {
        var line = "\(label) \(quoted(action.title))"
        if let verb = action.action { line += " -> \(self.verb(verb))" }
        if let form = action.form { line += " -> form \(quoted(form.id))" }
        if let style = action.style { line += " (\(style.rawValue))" }
        if action.disabled == true { line += " disabled" }
        if let confirm = action.confirm { line += " confirm \(quoted(confirm.title))" }
        out.add(depth, line)
    }

    static func verb(_ verb: PanelVerb) -> String {
        let name = SimulatorFormat.sanitized(verb.verb, max: 60)
        return verb.arguments.isEmpty ? name : "\(name) \(json(.object(verb.arguments)))"
    }

    private static func decorations(_ badges: [PanelBadge]?, _ accessories: [PanelAccessory]?, valueFirst: Bool = false) -> String {
        let badges = (badges ?? []).map { "[\(badgeText($0))]" }
        var parts = valueFirst ? [] : badges
        for accessory in accessories ?? [] {
            switch accessory {
            case .text(let text), .date(let text): parts.append(quoted(text))
            case .count(let count, _): parts.append("#\(count)")
            case .symbol(_, let label): parts.append(quoted(label))
            case .progress(let value): parts.append(value.map { "\(Int(($0 * 100).rounded()))%" } ?? "progress")
            case .unknown(let kind, _): parts.append("unknown accessory \(quoted(kind))")
            }
        }
        if valueFirst { parts += badges }
        return parts.isEmpty ? "" : " " + parts.joined(separator: " ")
    }

    private static func badgeText(_ badge: PanelBadge) -> String {
        quoted(badge.text) + (badge.role.map { " \($0.rawValue)" } ?? "")
    }

    private static func empty(_ text: String?) -> String {
        " (empty" + (text.map { ": \(quoted($0))" } ?? "") + ")"
    }

    private static func count(_ count: Int, _ noun: String) -> String {
        count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
    }

    /// A program's string: one line, capped, `\` and `"` escaped (`SimulatorFormat.sanitized`), in quotes.
    static func quoted(_ text: String) -> String {
        "\"" + SimulatorFormat.sanitized(text, max: maxText) + "\""
    }

    /// A program's JSON value on one capped line.
    static func json(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "?"
        // Encoded JSON escapes quotes and control characters itself; format and separator characters become spaces.
        let line = BrowserPage.safeLine(text)
        return line.count > maxText ? String(line.prefix(maxText)) + "…" : line
    }

    private struct Builder {
        private var lines: [String] = []
        private var dropped = 0

        mutating func add(_ depth: Int, _ text: String) {
            guard lines.count < PanelOutline.maxLines else {
                dropped += 1
                return
            }
            lines.append(String(repeating: "  ", count: depth) + text)
        }

        var finished: [String] {
            dropped == 0 ? lines : lines + ["... \(dropped) more line\(dropped == 1 ? "" : "s") not shown"]
        }
    }
}
