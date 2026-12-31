#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol

/// Rows over layouts, the table's side (ADR 0014, #733): the core (`TranscriptHostCore+Layouts`) decides what each row
/// shows and applies landings; here shown cells take their rows' kinds.
extension TranscriptTableCoordinator {
    /// Shown cells take their rows' current kind: a drawn cell its layout; a cell of the wrong kind (or another than the
    /// hosted row's own) is replaced.
    /// `only`: these table rows, else every shown row. `turning`: an expansion just changed (its chevron animates).
    func refreshDrawnCells(_ only: IndexSet? = nil, turning: Bool = false) {
        guard let tableView else { return }
        var replace = IndexSet()
        tableView.enumerateAvailableRowViews { rowView, row in
            guard row > 0, row <= items.count, only?.contains(row) ?? true, case .row = items[row - 1] else { return }
            let view = rowView.view(atColumn: 0)
            switch kind(ofItem: row - 1) {
            case .drawn(let layout), .waiting(.some(let layout)):
                if let cell = view as? TranscriptDrawnCell {
                    configure(cell, quiet: core.isQuiet(items[row - 1].id))
                    cell.show(layout, expansion: expansion(of: layout), animated: turning)
                    core.spendQuiet(row - 1, shown: layout)
                    cell.selection = textSelection.selection(in: layout.id)
                } else {
                    replace.insert(row)
                }
            case .waiting(.none):
                if !(view is TranscriptPlaceholderCell) { replace.insert(row) }
            case .hosted(let pending):
                if (view as? NSView) !== pendingQuestionCell(pending) { replace.insert(row) }
            }
        }
        guard !replace.isEmpty else { return }
        withoutAnimation { tableView.reloadData(forRowIndexes: replace, columnIndexes: IndexSet(integer: 0)) }
    }

    /// A drawn cell for `layout` (reused, else made).
    func drawnCell(_ layout: RowLayout, id: String) -> TranscriptDrawnCell {
        let cell = tableView?.makeView(withIdentifier: TranscriptDrawnCell.reuseIdentifier, owner: nil) as? TranscriptDrawnCell
            ?? {
                counters.drawnCellsMade += 1
                return TranscriptDrawnCell(frame: .zero)
            }()
        prepare(cell, layout, id: id)
        return cell
    }

    /// `cell` set up to show the row `id` with `layout`: a cell handed to the table, or one a retarget keeps (#816).
    func prepare(_ cell: TranscriptDrawnCell, _ layout: RowLayout, id: String) {
        let entersLive = core.shows(layout, id: id)
        if cell.agentEpoch != agentEpoch {
            // Last used for another agent: its row is not this one, even under the same id.
            cell.agentEpoch = agentEpoch
            cell.forgetRow()
        }
        configure(cell, quiet: core.isQuiet(id))
        cell.onToggle = { [weak self] key, defaultValue in self?.rowState.toggle(key, default: defaultValue) }
        cell.onEnter = { [weak self] id in self?.rowState.markEntered(id) ?? false }
        cell.messageActions = messageActions(forID: id)
        cell.sentAt = indexByID[id].flatMap { index in
            if case .row(let row) = items[index] { MessageTarget(row: row)?.sentAt } else { nil }
        }
        cell.stripReport = chrome.reports[id]
        cell.entersLive = entersLive
        cell.show(layout, expansion: expansion(of: layout))
        if let index = indexByID[id] { core.spendQuiet(index, shown: layout) }
        cell.entersLive = false
        cell.selection = textSelection.selection(in: id)
        cell.revalidateKeyboardFocus()
    }

    /// What a drawn cell takes from the surface: files, attachments, Retry, Open in Tasks, Reduce Motion, Copy's pasteboard,
    /// link clicks (#739).
    /// `quiet`: the row shows a catch-up's content (`quietRows`): drawn as laid out, no reveal.
    private func configure(_ cell: TranscriptDrawnCell, quiet: Bool = false) {
        counters.cellConfigures += 1
        cell.openLink = { [weak self] url, commandDown in self?.openLink(url, commandDown: commandDown) }
        cell.files = transcriptFiles
        cell.attachments = transcriptAttachments
        cell.reduceMotion = reduceMotion
        cell.revealsStreaming = textMotion && !quiet
        // Through the coordinator: the surface's current closures, whichever it hands over later.
        cell.retry = retry == nil ? nil : { [weak self] in self?.retry?() }
        cell.openTask = openTask == nil ? nil : { [weak self] key in self?.openTask?(key) }
        cell.openLanding = openLanding == nil ? nil : { [weak self] landing in self?.openLanding?(landing) }
        cell.archiveLanding = landingArchive
        cell.taskKeys = taskKeys
        cell.commands = commands
        cell.loadOutput = core.loadToolResults == nil ? nil : { [weak self] tool in self?.core.loadToolResults?([tool], true) }
        cell.openDiff = diffOpener == nil ? nil : { [weak self] path in self?.diffOpener?.open(path) }
        cell.pasteboard = messageActionContext.pasteboard
        cell.selectionController = textSelection
        cell.fullKeyboardAccess = { [weak self] in self?.fullKeyboardAccess() ?? false }
        cell.onKeyboardFocus = { [weak self] rowID, actionID in self?.keyboardFocusChanged(rowID: rowID, actionID: actionID) }
        cell.onKeyboardLeave = { [weak self] cell, forward, outOfTable in
            self?.keyboardLeft(cell, forward: forward, outOfTable: outOfTable)
        }
    }

    /// The table's text selection (#740): drawn rows' layouts and expansion; a change re-shows the rows it touched.
    func makeTextSelection() -> TranscriptSelectionController {
        let controller = TranscriptSelectionController(
            pasteboard: { [weak self] in self?.messageActionContext.pasteboard ?? MessagePasteboard { _ in } },
            layout: { [weak self] id in self?.layouts.drawn[id] },
            expansion: { [weak self] layout in self?.expansion(of: layout) ?? [:] })
        controller.onChange = { [weak self] old, new in self?.selectionChanged(from: old, to: new) }
        return controller
    }

    /// Shown drawn cells of the rows `old` and `new` take the selection.
    private func selectionChanged(from old: TranscriptSelection?, to new: TranscriptSelection?) {
        guard let tableView else { return }
        let rows = Set([old?.row, new?.row].compactMap { $0 })
        tableView.enumerateAvailableRowViews { rowView, _ in
            guard let cell = rowView.view(atColumn: 0) as? TranscriptDrawnCell, let id = cell.rowLayout?.id,
                  rows.contains(id) else { return }
            cell.selection = textSelection.selection(in: id)
        }
    }
}
#endif
