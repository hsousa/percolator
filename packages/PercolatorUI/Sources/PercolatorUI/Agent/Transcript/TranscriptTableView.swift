#if os(macOS)
import AppKit

/// The table, with a way back to its coordinator (tests reach the transcript's state through it).
final class TranscriptTableView: NSTableView {
    weak var coordinator: TranscriptTableCoordinator?

    /// The table never selects rows and has no keyboard use of its own: a click on blank transcript space must not take
    /// focus from the Composer.
    override var acceptsFirstResponder: Bool { false }

    /// Lets what lives inside a row (selectable text, buttons, a drawn cell and its toggles, Retry, tiles) take a click;
    /// never the table or a row view itself. Refused, the table keeps the mouse-down and the view never sees it.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        guard let view = responder as? NSView else { return false }
        if view is TranscriptDrawnCell { return true }
        var ancestor = view.superview
        while let current = ancestor, current !== self {
            if current is TranscriptCell || current is TranscriptDrawnCell { return true }
            ancestor = current.superview
        }
        return false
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

/// What a row far from the viewport gets when something asks for its view anyway (an accessibility client walking
/// every row has the table make each one): an empty view, no hosted SwiftUI, never measured. It becomes the hosted
/// cell once the row comes near the viewport (`TranscriptTableCoordinator.upgradePlaceholdersNearViewport`).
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
