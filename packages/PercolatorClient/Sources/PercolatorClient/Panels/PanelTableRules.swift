import PercolatorProtocol

/// A table's columns and sort as the person sees them (#1567, spec `docs/internals/panels.md` Table): the program's columns with
/// the person's order, widths and visibility on top. A column the program adds follows its neighbour, one it drops keeps what the
/// person set for when it comes back.
public enum PanelTableRules {
    /// The heading and sorting the program gave the title column, when it did.
    public static func title(of table: PanelTable) -> PanelColumnSpec? { table.columns.first { $0.id == PanelTable.titleColumn } }

    /// Every column but the title's, hidden ones too, in the order shown. A repeated id counts once.
    public static func columns(of table: PanelTable, saved: PanelTableColumns?) -> [PanelColumnSpec] {
        let specs = Dictionary(own(table).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return order(of: table, saved: saved).compactMap { specs[$0] }
    }

    public static func shownColumns(of table: PanelTable, saved: PanelTableColumns?) -> [PanelColumnSpec] {
        columns(of: table, saved: saved).filter { !isHidden($0, saved: saved) }
    }

    public static func isHidden(_ column: PanelColumnSpec, saved: PanelTableColumns?) -> Bool {
        saved?.hidden?[column.id] ?? (column.hidden == true)
    }

    /// `column` before `before` (nil: last).
    public static func moving(_ column: String, before: String?, in table: PanelTable, saved: PanelTableColumns?) -> PanelTableColumns {
        var result = saved ?? PanelTableColumns()
        var order = order(of: table, saved: saved)
        guard column != before, order.contains(column) else { return result }
        order.removeAll { $0 == column }
        order.insert(column, at: before.flatMap(order.firstIndex) ?? order.endIndex)
        result.order = order == own(table).map(\.id) ? nil : order
        return result
    }

    /// `column` past its neighbour among the shown columns (VoiceOver's Move Left and Move Right); nil = it is at that end.
    public static func moving(_ column: String, right: Bool, in table: PanelTable, saved: PanelTableColumns?) -> PanelTableColumns? {
        let shown = shownColumns(of: table, saved: saved).map(\.id)
        guard let index = shown.firstIndex(of: column) else { return nil }
        if right {
            guard index + 1 < shown.count else { return nil }
            return moving(column, before: index + 2 < shown.count ? shown[index + 2] : nil, in: table, saved: saved)
        }
        guard index > 0 else { return nil }
        return moving(column, before: shown[index - 1], in: table, saved: saved)
    }

    /// `width` nil = the column's own again.
    public static func resizing(_ column: String, to width: Double?, saved: PanelTableColumns?) -> PanelTableColumns {
        var result = saved ?? PanelTableColumns()
        var widths = result.widths ?? [:]
        widths[column] = width
        result.widths = widths.isEmpty ? nil : widths
        return result
    }

    public static func setting(_ column: PanelColumnSpec, hidden: Bool, saved: PanelTableColumns?) -> PanelTableColumns {
        var result = saved ?? PanelTableColumns()
        var states = result.hidden ?? [:]
        states[column.id] = hidden == (column.hidden == true) ? nil : hidden
        result.hidden = states.isEmpty ? nil : states
        return result
    }

    /// The person's sort, of columns the table still has and sorts by; empty = none chosen.
    public static func chosenSort(_ value: JSONValue?, in table: PanelTable) -> [PanelTableSort] {
        (PanelTableSort.list(from: value) ?? []).filter { isSortable($0.column, in: table) }
    }

    public static func isSortable(_ column: String, in table: PanelTable) -> Bool {
        table.columns.first { $0.id == column }?.sortable == true
    }

    /// What a click on a heading makes of the person's sort: ascending, then descending, then none; another column's comes second.
    public static func clicked(_ column: String, sort: [PanelTableSort]) -> [PanelTableSort] {
        guard let index = sort.firstIndex(where: { $0.column == column }) else {
            return Array(sort.prefix(PanelTableSort.maxColumns - 1)) + [PanelTableSort(column: column)]
        }
        var result = sort
        if sort[index].descending == true { result.remove(at: index) } else { result[index].descending = true }
        return result
    }

    private static func own(_ table: PanelTable) -> [PanelColumnSpec] {
        var seen: Set<String> = [PanelTable.titleColumn]
        return table.columns.filter { seen.insert($0.id).inserted }
    }

    /// The person's order with the columns it leaves out after their neighbours; ids the table no longer has stay in it.
    private static func order(of table: PanelTable, saved: PanelTableColumns?) -> [String] {
        let program = own(table).map(\.id)
        var seen: Set<String> = [PanelTable.titleColumn]
        var order = (saved?.order ?? []).filter { seen.insert($0).inserted }
        guard !order.isEmpty else { return program }
        for (index, id) in program.enumerated() where !order.contains(id) {
            let after = index == 0 ? nil : order.firstIndex(of: program[index - 1])
            order.insert(id, at: after.map { $0 + 1 } ?? 0)
        }
        return order
    }
}
