#if os(macOS)
import AppKit

extension TranscriptTableCoordinator {
    /// Eases the rows out at the bottom edge while content lies below it (#949); off when pinned.
    func updateBottomFade() {
        guard let scrollView else { return }
        let geometry = geometry()
        // The bottom spacer row is blank: nothing to fade until a real row lies below the edge.
        let rowsHeight = geometry.contentHeight - Self.edgeInset - bottomPadding.height
        fadeMask.apply(to: scrollView, strength: TranscriptBottomFade.strength(distanceBelow: TranscriptBottomFade.distanceBelow(
            offset: geometry.offset, contentHeight: rowsHeight, containerHeight: geometry.containerHeight
        )))
    }
}

/// The scroll view's mask: a gradient over the whole view, plus an opaque strip keeping the scroller at full strength.
/// Re-laid only when the strength or the view's size changes.
@MainActor final class TranscriptBottomFadeMask {
    private let layer = CALayer()
    private let gradient = CAGradientLayer()
    private let scrollerStrip = CALayer()
    private var strength = -1.0
    private var size = CGSize.zero

    func apply(to view: NSScrollView, strength: Double) {
        let size = view.bounds.size
        guard strength != self.strength || size != self.size else { return }
        self.strength = strength
        self.size = size
        view.wantsLayer = true
        guard strength > 0 else {
            view.layer?.mask = nil
            return
        }
        let stops = TranscriptBottomFade.maskStops(height: Double(size.height), strength: strength)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = view.bounds
        // Unit space follows the masked layer's contents: flipped contents have their bottom at y = 1.
        let flipped = view.layer?.contentsAreFlipped() ?? false
        gradient.frame = layer.bounds
        gradient.startPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
        gradient.endPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
        gradient.locations = stops.locations.map { NSNumber(value: $0) }
        gradient.colors = stops.alphas.map { CGColor(gray: 0, alpha: $0) }
        // Full height, so only its horizontal place matters.
        let scroller = view.verticalScroller?.frame ?? .zero
        scrollerStrip.frame = CGRect(x: scroller.minX, y: 0, width: scroller.width, height: size.height)
        scrollerStrip.backgroundColor = CGColor(gray: 0, alpha: 1)
        if gradient.superlayer == nil {
            layer.addSublayer(gradient)
            layer.addSublayer(scrollerStrip)
        }
        view.layer?.mask = layer
        CATransaction.commit()
    }
}
#endif
