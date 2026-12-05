#if os(macOS)
import AppKit

/// Text selection in a drawn row (#740): a press on no control selects (drag, shift-click extends, double-click a word,
/// triple-click a paragraph), drawn as a highlight under the text; Copy and Select All while the cell has focus. Rules
/// live in `RowTextMap` and `TranscriptSelectionController`; the cell hit-tests and draws.
extension TranscriptDrawnCell: NSUserInterfaceValidations {
    /// The row's texts as drawn now (the clips at their scroll offsets).
    var textMap: RowTextMap? {
        guard let rowLayout else { return nil }
        let clips = clipViews.filter { !$0.isHidden }
        return RowTextMap(rowLayout, geometry: geometry, isShown: isShown, scroll: { slot in
            clips.first { $0.slot == slot }?.scrollOffset ?? 0
        })
    }

    /// The caret under `point` (cell coordinates).
    func textPosition(at point: CGPoint) -> TranscriptTextPosition? {
        textMap?.position(at: CGPoint(x: point.x - Self.contentX(width: Double(bounds.width)), y: point.y))
    }

    /// A press at `point` on no control: a caret (`clickCount` 1: clears, a drag grows it), the word (2) or paragraph
    /// (3+) under it; `extending` (shift) grows the row's selection from its anchor instead.
    func beginSelection(at point: CGPoint, clickCount: Int, extending: Bool) {
        guard let map = textMap, let position = textPosition(at: point) else {
            selectionDrag = nil
            select(nil)
            return
        }
        if extending, let current = selection, current.row == map.row {
            let anchor = TranscriptSelection(current.anchor, current.anchor)
            selectionDrag = (anchor, .character)
            select(map.extend(anchor, to: position, by: .character))
            return
        }
        let granularity = SelectionGranularity(clickCount: clickCount)
        let anchor = map.expand(position, by: granularity)
        selectionDrag = (anchor, granularity)
        select(granularity == .character ? nil : anchor)
    }

    /// The drag reached `point`: the selection runs from the press's range to there (within this row).
    func dragSelection(to point: CGPoint) {
        guard let (anchor, granularity) = selectionDrag, let map = textMap, let position = textPosition(at: point) else { return }
        select(map.extend(anchor, to: position, by: granularity))
    }

    func endSelection() { selectionDrag = nil }

    /// Sets the selection (the table's when there is one, which shows it here); one with text takes focus, so Copy and
    /// Select All reach the cell.
    func select(_ new: TranscriptSelection?) {
        let new = new?.isEmpty == true ? nil : new
        if let selectionController {
            selectionController.select(new)
            selection = selectionController.selection(in: rowLayout?.id ?? "")
        } else {
            selection = new
        }
        if new != nil { takeFocus() }
    }

    private func takeFocus() {
        guard let window, window.firstResponder !== self else { return }
        takingFocus = true
        window.makeFirstResponder(self)
        takingFocus = false
    }

    /// Only for a selection (`takeFocus`): a click on a drawn row never takes focus from the Composer.
    override var acceptsFirstResponder: Bool { takingFocus }

    override func becomeFirstResponder() -> Bool {
        enteredByKeyboard()
        needsDisplay = true
        updateClipHighlights()
        return true
    }

    override func resignFirstResponder() -> Bool {
        focusKeyboard(nil)
        needsDisplay = true
        updateClipHighlights()
        return true
    }

    /// The selected text, as Copy writes it.
    var selectedText: String? {
        if let selectionController { return selectionController.copiedText }
        guard let selection, let text = textMap?.string(for: selection), !text.isEmpty else { return nil }
        return text
    }

    @objc func copy(_ sender: Any?) {
        guard let text = selectedText else { return SystemBeep.play() }
        pasteboard.setString(text)
    }

    override func selectAll(_ sender: Any?) {
        if let selectionController, let id = rowLayout?.id {
            selectionController.selectAll(in: id)
            selection = selectionController.selection(in: id)
            if selection != nil { takeFocus() }
        } else {
            select(textMap?.all())
        }
    }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): selectedText != nil
        case #selector(selectAll(_:)): rowLayout != nil
        default: true
        }
    }

    // MARK: Drawing

    /// The highlight colour: the system's while this row has focus in the key window, else the unemphasized one.
    var selectionColor: NSColor { AppKitTranscriptColours.color(.selection(emphasized: selectionEmphasized)) }

    /// This row has focus in the key window.
    var selectionEmphasized: Bool { window?.isKeyWindow == true && window?.firstResponder === self }

    /// The highlight of the row's own texts (row coordinates).
    var selectionHighlights: [CGRect] {
        guard let selection, let textMap else { return [] }
        return textMap.highlights(for: selection).row
    }

    func selectionDidChange() {
        needsDisplay = true
        updateClipHighlights()
    }

    /// Each shown clip view's part of the highlight, in its content's coordinates.
    func updateClipHighlights() {
        let clips = selection.flatMap { selection in textMap?.highlights(for: selection).clips } ?? []
        let color = selectionColor
        for view in clipViews {
            let rects = view.isHidden ? [] : clips.first { $0.slot == view.slot }?.rects ?? []
            view.highlight(rects, color: color)
        }
    }
}
#endif
