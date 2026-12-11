#if os(macOS)
import AppKit

/// The table, with a way back to its coordinator (tests reach the transcript's state through it).
final class TranscriptTableView: NSTableView {
    weak var coordinator: TranscriptTableCoordinator?

    /// The table never selects rows and has no keyboard use of its own: a click on blank transcript space must not take
    /// focus from the Composer.
    override var acceptsFirstResponder: Bool { false }

    /// With Full Keyboard Access on, the window's tab order stops at the table, which hands focus to a message row in
    /// view (#200: SwiftUI's key view loop never reaches the rows inside it).
    override var canBecomeKeyView: Bool { coordinator?.keyboardEntryCell(forward: true) != nil }

    override func becomeFirstResponder() -> Bool {
        let forward = window?.keyViewSelectionDirection != .selectingPrevious
        guard let coordinator, coordinator.keyboardEntryCell(forward: forward) != nil else { return false }
        coordinator.handOverKeyboardFocus(forward: forward)
        return true
    }

    /// Lets what lives inside a row (a drawn cell and its toggles, Retry, tiles, Load earlier, the pending question card)
    /// take a click; never the table or a row view itself. Refused, the table keeps the mouse-down and the view never sees it.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        guard let view = responder as? NSView else { return false }
        if view is TranscriptDrawnCell || view is TranscriptPendingQuestionCell { return true }
        var ancestor = view.superview
        while let current = ancestor, current !== self {
            if current is TranscriptDrawnCell || current is TranscriptLoadEarlierCell || current is TranscriptPendingQuestionCell {
                return true
            }
            ancestor = current.superview
        }
        return false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        coordinator?.tableMovedToWindow(window)
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        coordinator?.liveResizeEnded()
    }

    // MARK: Pointer (#739)

    /// One tracking area for the whole table (never one per row): the hovered row's strip and the link under the pointer.
    private var pointerArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointerArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        coordinator?.pointerMoved(toWindow: event.locationInWindow)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        coordinator?.pointerMoved(toWindow: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        coordinator?.pointerMoved(toWindow: nil)
    }
}

/// The transcript's row view: its cell always fills it (#764), the row's gap below its content included (#1338: a
/// drawn message's strip lies there, inside its own cell: an accessibility element outside its cell is never hittable);
/// the hosted question card stops above the gap. An animated `noteHeightOfRows` resizes the row view but could leave the
/// cell at its old height: the expanded body drew nothing and its regions lay outside the cell, so XCUITest found a tool
/// picture's button not hittable.
final class TranscriptTableRowView: NSTableRowView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("transcript-row")

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuseIdentifier
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitCell()
    }

    override func layout() {
        super.layout()
        fitCell()
    }

    /// Never sets the cell's frame here: `didAddSubview` runs inside AppKit's `addSubview`, before the cell's autoresizing
    /// constraints are settled, and a frame change then threw "Unexpected autoresizing constraint count" while a fast
    /// scroll added row views. `layout()` fits it before the row draws.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        needsLayout = true
    }

    /// The row's gap below its content (`TranscriptHostCore.gap(belowItem:)`), never more than the row.
    var gap: Double {
        let table = superview as? TranscriptTableView
        let row = table?.row(for: self) ?? -1
        return min(row >= 0 ? table?.coordinator?.gap(ofTableRow: row) ?? 0 : 0, Double(bounds.height))
    }

    /// `cell`'s frame: the row's bounds; a hosted card's above the gap.
    func frame(for cell: NSView) -> NSRect {
        guard cell is TranscriptPendingQuestionCell else { return bounds }
        let gap = CGFloat(gap)
        return NSRect(x: 0, y: isFlipped ? 0 : gap, width: bounds.width, height: bounds.height - gap)
    }

    func fitCell() {
        for cell in subviews where cell is TranscriptDrawnCell || cell is TranscriptPlaceholderCell
            || cell is TranscriptLoadEarlierCell || cell is TranscriptPendingQuestionCell {
            let frame = frame(for: cell)
            if cell.frame != frame { cell.frame = frame }
        }
    }
}

/// A row whose first layout hasn't landed yet: an empty view at `TranscriptColumn.placeholderHeight`, replaced by its
/// drawn cell when the layout lands.
final class TranscriptPlaceholderCell: NSView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("transcript-placeholder")

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuseIdentifier
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
#endif
