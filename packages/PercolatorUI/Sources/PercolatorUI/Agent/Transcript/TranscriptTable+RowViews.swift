#if os(macOS)
import AppKit

/// Items changing under the row views the table keeps (#816, #991).
extension TranscriptTableCoordinator {
    /// The items changed without `reloadData` (#816: it frees every row view and cell, and the table makes them again):
    /// the table takes the new count (rows come or go at the end) and the row views it holds show the rows now at their
    /// indices. Never `insertRows` above a shown row (#991): `NSTableView` then moved that row view no more, whatever
    /// heights changed, until a scroll, and a transcript's end was cut off.
    func renumberKeepingRowViews(_ tableView: NSTableView) {
        tableView.noteNumberOfRowsChanged()
        let all = Self.tableRows(IndexSet(items.indices))
        guard !all.isEmpty else { return }
        reshow(all, in: tableView)
        tableView.noteHeightOfRows(withIndexesChanged: all)
        // A kept row view's gap can move with its height unchanged (#1338): its cell is placed again.
        tableView.enumerateAvailableRowViews { rowView, _ in rowView.needsLayout = true }
    }

    /// The shown views of `tableRows` take their (new) items: a drawn cell its row, Load earlier its state; a view of
    /// the wrong kind (a placeholder for a laid-out row, Load earlier for a row, anything but its own cell for the
    /// hosted row, any view for the bottom spacer) is replaced.
    private func reshow(_ tableRows: IndexSet, in tableView: NSTableView) {
        var replace = IndexSet()
        tableView.enumerateAvailableRowViews { rowView, row in
            guard tableRows.contains(row) else { return }
            let view = rowView.view(atColumn: 0)
            switch items[row - 1] {
            case .bottom:
                if view != nil { replace.insert(row) }
            case .loadEarlier:
                if let cell = view as? TranscriptLoadEarlierCell {
                    configure(cell)
                } else {
                    replace.insert(row)
                }
            case .row:
                switch kind(ofItem: row - 1) {
                case .drawn(let layout), .waiting(.some(let layout)):
                    if let cell = view as? TranscriptDrawnCell {
                        prepare(cell, layout, id: items[row - 1].id)
                    } else {
                        replace.insert(row)
                    }
                case .waiting(.none):
                    if view is TranscriptPlaceholderCell {
                        counters.placeholders += 1
                    } else {
                        replace.insert(row)
                    }
                case .hosted(let pending):
                    if (view as? NSView) !== pendingQuestionCell(pending) { replace.insert(row) }
                }
            }
        }
        if !replace.isEmpty { tableView.reloadData(forRowIndexes: replace, columnIndexes: IndexSet(integer: 0)) }
    }
}
#endif
