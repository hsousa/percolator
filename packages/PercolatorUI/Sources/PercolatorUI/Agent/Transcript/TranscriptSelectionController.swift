import Foundation

/// A transcript's text selection (#740), one per table: outlives the cells (reuse, scrolling), so a row scrolled away and
/// back keeps it and Copy works with the row off screen. Within one reply now (ADR 0014). Cells hit-test and draw;
/// what the selection holds and copies lives here. AppKit/UIKit-free: both hosts drive it.
@MainActor final class TranscriptSelectionController {
    private(set) var selection: TranscriptSelection?
    /// Told after each change (old, new): the host redraws the rows it touched.
    var onChange: ((_ old: TranscriptSelection?, _ new: TranscriptSelection?) -> Void)?
    /// Where Copy writes now (the surface's `MessageActionContext.pasteboard`, whichever it hands over).
    private let pasteboard: () -> MessagePasteboard
    /// The row's current layout (nil: not drawn: the selection goes).
    private let layout: (String) -> RowLayout?
    /// The row's expansion now (`TranscriptRowState`).
    private let expansion: (RowLayout) -> Expansion

    init(pasteboard: @escaping () -> MessagePasteboard, layout: @escaping (String) -> RowLayout?,
         expansion: @escaping (RowLayout) -> Expansion) {
        self.pasteboard = pasteboard
        self.layout = layout
        self.expansion = expansion
    }

    /// Sets the selection; an empty one is none.
    func select(_ selection: TranscriptSelection?) {
        let new = selection?.isEmpty == true ? nil : selection
        guard new != self.selection else { return }
        let old = self.selection
        self.selection = new
        onChange?(old, new)
    }

    /// The selection if it is in `row`.
    func selection(in row: String) -> TranscriptSelection? { selection?.row == row ? selection : nil }

    /// The selected row's texts as they settle now.
    private func map() -> RowTextMap? {
        guard let selection, let layout = layout(selection.row) else { return nil }
        return RowTextMap(layout, expansion: expansion(layout))
    }

    /// What Copy writes now; nil: nothing selected (or nothing of it shows).
    var copiedText: String? {
        guard let selection, let text = map()?.string(for: selection), !text.isEmpty else { return nil }
        return text
    }

    /// Writes the selected text; false when there is none.
    @discardableResult
    func copy() -> Bool {
        guard let copiedText else { return false }
        pasteboard().setString(copiedText)
        return true
    }

    /// Selects all of `row` (the focused row asking), replacing a selection elsewhere.
    func selectAll(in row: String) {
        guard let layout = layout(row) else { return }
        select(RowTextMap(layout, expansion: expansion(layout)).all())
    }

    /// Drops the selection when its row is gone or no longer drawn.
    func retain(ids: Set<String>) {
        guard let selection, !ids.contains(selection.row) || layout(selection.row) == nil else { return }
        select(nil)
    }
}
