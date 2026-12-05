#if os(macOS)
import AppKit

/// Keyboard access to the drawn message rows' toolbars (#200). SwiftUI's key view loop stops at the table (never at the
/// rows inside it), which hands focus to a message row in view; Tab and Shift-Tab walk a row's buttons, then the next or
/// previous message row in view, then out of the table.
extension TranscriptTableCoordinator {
    /// The drawn message rows in view that are key views (Full Keyboard Access on), top to bottom.
    func keyboardCells() -> [TranscriptDrawnCell] {
        guard let tableView, fullKeyboardAccess() else { return [] }
        let shown = tableView.rows(in: tableView.visibleRect)
        return (shown.lowerBound ..< shown.upperBound).compactMap {
            tableView.view(atColumn: 0, row: $0, makeIfNecessary: false) as? TranscriptDrawnCell
        }.filter(\.keyboardCapable)
    }

    /// The row Tab (`forward`: the first in view) or Shift-Tab (the last) enters the table at; nil: none.
    func keyboardEntryCell(forward: Bool) -> TranscriptDrawnCell? {
        forward ? keyboardCells().first : keyboardCells().last
    }

    /// `cell`'s toolbar was walked past (Tab `forward`, else Shift-Tab): the next or previous message row in view, else
    /// out of the table. A row out of view (scrolled away) enters the rows in view at their first (Tab) or last;
    /// `outOfTable` (⌃⇥, ⌃⇧⇥) leaves at once.
    func keyboardLeft(_ cell: TranscriptDrawnCell, forward: Bool, outOfTable: Bool = false) {
        let cells = outOfTable ? [] : keyboardCells()
        let next: TranscriptDrawnCell? = if let index = cells.firstIndex(where: { $0 === cell }) {
            cells.indices.contains(forward ? index + 1 : index - 1) ? cells[forward ? index + 1 : index - 1] : nil
        } else {
            forward ? cells.first : cells.last
        }
        if let next { return next.takeKeyboardFocus(forward: forward) }
        guard let tableView else { return }
        chrome.leaveTable(tableView, forward)
    }

    /// The table took focus from the window's key view loop: on the next turn (the window is mid-change now) it hands it
    /// to the row Tab (`forward`) or Shift-Tab enters at; with no row to take it, focus moves on out of the table.
    func handOverKeyboardFocus(forward: Bool) {
        onNextTurn { coordinator in
            guard let table = coordinator.tableView, table.window?.firstResponder === table else { return }
            coordinator.keyboardEntryCell(forward: forward)?.takeKeyboardFocus(forward: forward)
            if table.window?.firstResponder === table { coordinator.chrome.leaveTable(table, forward) }
        }
    }

    /// The overlay's keyboard focus becomes `focus` on the next turn (never inside an update); the last one asked wins.
    func setKeyboardFocus(_ focus: MessageStripKeyFocus?) {
        let scheduled = chrome.pendingKeyboardFocus != nil
        chrome.pendingKeyboardFocus = .some(focus)
        guard !scheduled else { return }
        onNextTurn { coordinator in
            guard let pending = coordinator.chrome.pendingKeyboardFocus else { return }
            coordinator.chrome.pendingKeyboardFocus = nil
            if coordinator.chromeModel.keyboardFocus != pending { coordinator.chromeModel.keyboardFocus = pending }
        }
    }

    /// The overlay's keyboard focus as it will be: a pending change, else the model's.
    var keyboardFocus: MessageStripKeyFocus? {
        if let pending = chrome.pendingKeyboardFocus { return pending }
        return chromeModel.keyboardFocus
    }

    /// A drawn cell's toolbar focus moved: row `rowID`'s button `actionID` is focused, or (nil) that row's is not.
    func keyboardFocusChanged(rowID: String, actionID: String?) {
        if let actionID {
            setKeyboardFocus(MessageStripKeyFocus(rowID: rowID, actionID: actionID))
            scheduleChromeRefresh()
        } else if keyboardFocus?.rowID == rowID {
            setKeyboardFocus(nil)
        }
    }
}
#endif
