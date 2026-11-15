import QuartzCore

/// The spinner's drawing, shared by the AppKit and UIKit hosts (`GlyphSpinner+macOS`/`+iOS`, #641): an open arc in a
/// `CAShapeLayer` turned by a repeating Core Animation rotation, so it animates on the render server and the main thread
/// does nothing per frame (a SwiftUI `TimelineView` re-evaluated every frame per working row). Under Reduce Motion it
/// stands still (still an arc, so still not a dot).
@MainActor
final class GlyphSpinnerArc {
    static let animationKey = "percolator.spinner.rotation"
    /// How much of the circle is stroked.
    static let strokeEnd: CGFloat = 0.7
    /// One turn a second.
    static let period: CFTimeInterval = 1

    /// The turn in radians: clockwise on screen.
    static var turn: CGFloat { clockwiseIsNegative ? -2 * .pi : 2 * .pi }

    /// CA's y axis points up on macOS, so clockwise on screen is a decreasing angle there and increasing on iOS. The
    /// turn and the stroke share it, so the still arc (Reduce Motion) has its gap at the top right on both.
    private static var clockwiseIsNegative: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    let layer = CAShapeLayer()
    /// The last `update`'s Reduce Motion; nil before the first (nothing to resume).
    private var reduceMotion: Bool?

    init(lineWidth: CGFloat) {
        layer.lineWidth = lineWidth
        layer.lineCap = .round
        layer.fillColor = nil
        layer.strokeStart = 0
        layer.strokeEnd = Self.strokeEnd
    }

    /// Applies colour and motion. Leaves a running rotation alone (re-adding it would restart the turn).
    func update(color: CGColor, reduceMotion: Bool) {
        // A sublayer the host added animates property changes implicitly; a recolour must not fade.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if layer.strokeColor != color { layer.strokeColor = color }
        self.reduceMotion = reduceMotion
        applyMotion(reduceMotion: reduceMotion)
    }

    /// Re-applies the last `update` (a host calls it on entering a window: the system may have stripped the animation).
    func resume() {
        guard let reduceMotion else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        applyMotion(reduceMotion: reduceMotion)
    }

    private func applyMotion(reduceMotion: Bool) {
        let spinning = layer.animation(forKey: Self.animationKey) != nil
        if reduceMotion, spinning {
            layer.removeAnimation(forKey: Self.animationKey)
        } else if !reduceMotion, !spinning {
            let spin = Self.rotation()
            // On a whole second of media time, so every spinner shows the same angle whenever it appeared.
            spin.beginTime = layer.convertTime(CACurrentMediaTime().rounded(.down), from: nil)
            layer.add(spin, forKey: Self.animationKey)
        }
    }

    /// Fits the arc to `bounds` (the host's) at `scale` (the screen's, so the stroke stays sharp).
    func layout(in bounds: CGRect, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // A host laid out before it has a screen reports 0: keep the last real scale.
        if scale > 0 { layer.contentsScale = scale }
        guard layer.frame != bounds || layer.path == nil else { return }
        layer.frame = bounds
        // Inset by half the line so the stroke stays inside the square; from 3 o'clock, clockwise on screen.
        let circle = layer.bounds.insetBy(dx: layer.lineWidth / 2, dy: layer.lineWidth / 2)
        let path = CGMutablePath()
        path.addArc(
            center: CGPoint(x: circle.midX, y: circle.midY), radius: max(0, circle.width / 2), startAngle: 0,
            endAngle: Self.turn, clockwise: Self.clockwiseIsNegative
        )
        layer.path = path
    }

    private static func rotation() -> CABasicAnimation {
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.byValue = turn
        spin.duration = period
        spin.repeatCount = .infinity
        spin.timingFunction = CAMediaTimingFunction(name: .linear)
        // Kept while the app is in the background or the host leaves its window (a reused cell).
        spin.isRemovedOnCompletion = false
        return spin
    }
}
