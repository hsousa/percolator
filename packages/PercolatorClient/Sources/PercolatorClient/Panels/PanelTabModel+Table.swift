import Observation
import PercolatorProtocol

/// A table (#1567, spec `docs/internals/panels.md` Table): its rows are a list's. The person's sort is a value of the tab's state
/// under the table's id, so a change reruns the program; their columns are saved with the tab and never do.
extension PanelTabModel {
    /// Columns shown before the mirror has them.
    struct ColumnsEdit {
        let id: Int
        let columns: PanelTableColumns?
        /// What the mirror had when it was sent: the edit shows until that changes (the answer may come before the upsert).
        let replaced: PanelTableColumns?
        var answered = false
    }

    public var table: PanelTable? {
        guard case .table(let table)? = tree?.body else { return nil }
        return table
    }

    // MARK: Sort

    /// The person's sort; empty = the rows are in the program's order.
    public var chosenSort: [PanelTableSort] { table.map { PanelTableRules.chosenSort(value(of: $0.id), in: $0) } ?? [] }

    /// A click on a column's heading.
    public func clickSort(_ column: String) {
        guard let table, PanelTableRules.isSortable(column, in: table) else { return }
        setSort(PanelTableRules.clicked(column, sort: chosenSort))
    }

    /// Replaces the person's sort; empty = the program's order.
    public func setSort(_ sort: [PanelTableSort]) {
        guard let table, sort != chosenSort else { return }
        setValue(PanelTableSort.value(of: sort), for: table.id, debounced: false)
    }

    // MARK: Columns

    /// The daemon keeps columns (an older one in the window doesn't): they can be changed only then.
    public var canSetColumns: Bool { source.supports(method: "panel.setColumns") }

    /// The person's columns of the table as shown.
    public var savedColumns: PanelTableColumns? {
        guard let table else { return nil }
        let stored = tab?.tables?[table.id]
        guard let edit = columnEdits[table.id], !edit.answered || stored == edit.replaced else { return stored }
        return edit.columns
    }

    /// Shown at once, saved by the daemon; a refusal takes it back.
    public func setColumns(_ columns: PanelTableColumns?) {
        guard let table, canSetColumns else { return }
        let columns = columns.flatMap { $0.isEmpty ? nil : $0 }
        guard columns != savedColumns else { return }
        nextColumnsEdit += 1
        let id = nextColumnsEdit
        columnEdits[table.id] = ColumnsEdit(id: id, columns: columns, replaced: tab?.tables?[table.id])
        Task { [weak self, source, key] in
            var failure: (any Error)?
            do {
                try await source.setPanelColumns(session: key.session, tab: key.tab, table: table.id, columns: columns)
            } catch {
                failure = error
            }
            guard let self else { return }
            if let failure { actionError = Self.message(failure) }
            // A newer change took its place: its own answer decides.
            guard columnEdits[table.id]?.id == id else { return }
            guard failure == nil else { return columnEdits[table.id] = nil }
            columnEdits[table.id]?.answered = true
            dropColumnsEdit(id, of: table.id)
        }
    }

    /// Once the mirror moved on from what the edit replaced, now or later: kept, it would show again when another client puts that back.
    private func dropColumnsEdit(_ id: Int, of table: String) {
        guard let edit = columnEdits[table], edit.id == id else { return }
        let moved = withObservationTracking { tab?.tables?[table] != edit.replaced } onChange: { [weak self] in
            Task { @MainActor in self?.dropColumnsEdit(id, of: table) }
        }
        if moved { columnEdits[table] = nil }
    }
}
