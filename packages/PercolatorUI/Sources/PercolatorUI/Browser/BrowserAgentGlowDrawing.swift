import QuartzCore
import SwiftUI

/// The glow around a page an agent drives (#1679, #1681), for both apps' host views: the accent line and its fade inwards.
/// It pulses on a repeating Core Animation, so the render server animates and the main thread does nothing per frame (as
/// `GlyphSpinnerArc`); under Reduce Motion it stands still.
@MainActor public final class BrowserAgentGlowDrawing {
    static let animationKey = "percolator.browser.agent-glow"
    static let depth: CGFloat = 16
    private static let lineWidth: CGFloat = 2

    public let layer = CALayer()
    let line = CAShapeLayer()
    /// Top, bottom, left, right.
    let fades = (0..<4).map { _ in CAGradientLayer() }
    /// The host's layers count y from the bottom (AppKit), not from the top (UIKit).
    private let yPointsUp: Bool

    public init(yPointsUp: Bool) {
        self.yPointsUp = yPointsUp
        layer.masksToBounds = true
        line.fillColor = nil
        line.lineWidth = Self.lineWidth * 2 // Its outer half is cut off: by the bounds, at a corner by what clips the page.
        let (top, bottom): (CGFloat, CGFloat) = yPointsUp ? (1, 0) : (0, 1)
        // Each fades from its edge inwards.
        let ends: [(CGPoint, CGPoint)] = [
            (CGPoint(x: 0.5, y: top), CGPoint(x: 0.5, y: bottom)), (CGPoint(x: 0.5, y: bottom), CGPoint(x: 0.5, y: top)),
            (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5)), (CGPoint(x: 1, y: 0.5), CGPoint(x: 0, y: 0.5)),
        ]
        for (fade, end) in zip(fades, ends) {
            (fade.startPoint, fade.endPoint) = end
            layer.addSublayer(fade)
        }
        layer.addSublayer(line)
    }

    public var isPulsing: Bool { layer.animation(forKey: Self.animationKey) != nil }

    /// `corners` as seen on screen; `scale` = the screen's, where the host's layers don't get it by themselves (UIKit).
    public func layout(in bounds: CGRect, corners: RectangleCornerRadii, scale: CGFloat? = nil) {
        Self.withoutAnimation {
            if let scale { line.contentsScale = scale }
            layer.frame = bounds
            // The shape's y points down: with y up, top and bottom swap.
            let drawn = yPointsUp ? RectangleCornerRadii(
                topLeading: corners.bottomLeading, bottomLeading: corners.topLeading,
                bottomTrailing: corners.topTrailing, topTrailing: corners.bottomTrailing) : corners
            // No mask of its own at the corners: two antialiased edges on one curve let the page through between them.
            line.frame = CGRect(origin: .zero, size: bounds.size)
            line.path = UnevenRoundedRectangle(cornerRadii: drawn, style: .circular).path(in: line.frame).cgPath
            let (across, up) = (bounds.width, bounds.height)
            let depth = min(Self.depth, across / 2, up / 2)
            let (first, last) = (CGRect(x: 0, y: 0, width: across, height: depth), CGRect(x: 0, y: up - depth, width: across, height: depth))
            fades[0].frame = yPointsUp ? last : first
            fades[1].frame = yPointsUp ? first : last
            fades[2].frame = CGRect(x: 0, y: 0, width: depth, height: up)
            fades[3].frame = CGRect(x: across - depth, y: 0, width: depth, height: up)
        }
    }

    public func apply(accent: CGColor) {
        Self.withoutAnimation {
            line.strokeColor = accent
            for fade in fades { fade.colors = [0.55, 0].map { accent.copy(alpha: $0) ?? accent } }
        }
    }

    /// Again whenever the host joins a window: the system may strip the animation while it is out of one.
    public func applyMotion(reduceMotion: Bool) {
        if reduceMotion {
            layer.removeAnimation(forKey: Self.animationKey)
        } else if !isPulsing {
            let pulse = CABasicAnimation(keyPath: "opacity")
            (pulse.fromValue, pulse.toValue) = (1, 0.45)
            pulse.duration = 1.4
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            pulse.isRemovedOnCompletion = false
            layer.add(pulse, forKey: Self.animationKey)
        }
    }

    private static func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
