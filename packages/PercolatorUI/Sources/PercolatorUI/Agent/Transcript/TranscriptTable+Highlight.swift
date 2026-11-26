#if os(macOS)
import AppKit

/// The flash on the row a jump landed on (#871): a tint over it that fades away; under Reduce Motion it stays still and
/// then goes. A view of the table's own over the row, so it survives the row's cell being replaced as its layout lands.
extension TranscriptTableCoordinator {
    struct HighlightState {
        var rowID: String?
        var view: TranscriptHighlightView?
        var removal: Task<Void, Never>?
    }

    static let highlightDuration = Duration.milliseconds(1600)
    static let highlightFade = 0.4

    func highlight(rowID: String) {
        clearHighlight()
        guard let tableView else { return }
        let view = TranscriptHighlightView()
        tableView.addSubview(view)
        highlightState = HighlightState(rowID: rowID, view: view)
        placeHighlight()
        highlightState.removal = Task { [weak self, weak view, clock = highlightClock] in
            do { try await clock.sleep(for: Self.highlightDuration) } catch { return }
            guard let self, let view else { return }
            if !self.reduceMotion {
                view.fade(over: Self.highlightFade)
                do { try await clock.sleep(for: .seconds(Self.highlightFade)) } catch { return }
            }
            self.clearHighlight()
        }
    }

    /// Keeps the tint over its row as rows above change height or the table rebuilds.
    func placeHighlight() {
        guard let tableView, let rowID = highlightState.rowID, let view = highlightState.view,
              let index = core.indexByID[rowID], index + 1 < tableView.numberOfRows else { return }
        let rect = tableView.rect(ofRow: index + 1)
        let width = min(rect.width, Double(ContentWidth.conversation))
        view.frame = NSRect(x: rect.midX - width / 2, y: rect.minY, width: width, height: rect.height)
        if tableView.subviews.last !== view { tableView.addSubview(view, positioned: .above, relativeTo: nil) }
    }

    func clearHighlight() {
        highlightState.removal?.cancel()
        highlightState.view?.removeFromSuperview()
        highlightState = HighlightState()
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
