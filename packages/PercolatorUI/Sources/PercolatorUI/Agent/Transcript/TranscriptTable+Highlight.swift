#if os(macOS)
import AppKit

/// The flash on the row a jump landed on (#871): a tint over it, timed by the core (`TranscriptHostCore.highlight`,
/// #1085). A view of the table's own over the row, so it survives the row's cell being replaced as its layout lands.
extension TranscriptTableCoordinator {
    func showHighlight(rowID: String) {
        removeHighlight()
        guard let tableView else { return }
        let view = TranscriptHighlightView()
        tableView.addSubview(view)
        highlightView = view
        placeHighlight()
    }

    func fadeHighlight(over duration: Double) { highlightView?.fade(over: duration) }

    func removeHighlight() {
        highlightView?.removeFromSuperview()
        highlightView = nil
    }

    /// Keeps the tint over its row as rows above change height or the table rebuilds.
    func placeHighlight() {
        guard let tableView, let rowID = core.highlightedRowID, let view = highlightView,
              let index = core.indexByID[rowID], index + 1 < tableView.numberOfRows else { return }
        let rect = TranscriptGap.highlight(of: tableView.rect(ofRow: index + 1), gap: core.gap(belowItem: index))
        let width = min(rect.width, Double(ContentWidth.conversation))
        view.frame = NSRect(x: rect.midX - width / 2, y: rect.minY, width: width, height: rect.height)
        if tableView.subviews.last !== view { tableView.addSubview(view, positioned: .above, relativeTo: nil) }
    }
}

/// Takes no clicks and says nothing to accessibility.
final class TranscriptHighlightView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not decoded") }

    /// Outside any async context, where the animation group's synchronous form is the one picked.
    func fade(over duration: Double) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            animator().alphaValue = 0
        }
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
        layer?.cornerRadius = 8
    }
}
#endif
