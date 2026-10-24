import CoreGraphics
import PercolatorProtocol

/// The inspector's width as a share of the window: `SessionLayout.sideFraction` in, a user resize back out.
enum InspectorWidth {
    static let minimum: CGFloat = 220
    static let maximum: CGFloat = 520
    /// Used until the window's width is known.
    static let fallbackIdeal: CGFloat = 300
    /// Differences below this are layout rounding, not a person dragging the divider.
    static let tolerance: CGFloat = 2

    static func ideal(fraction: Double, total: CGFloat) -> CGFloat {
        guard total.isFinite, total > 0 else { return fallbackIdeal }
        return min(max(total * fraction, minimum), maximum)
    }

    static func fraction(width: CGFloat, total: CGFloat) -> Double {
        let range = SessionLayout.fractionRange
        return min(max(Double(width / total), range.lowerBound), range.upperBound)
    }

    /// The fraction to send when the panel is measurably not the width the daemon's fraction gives it, else nil.
    static func resizedFraction(measured: CGFloat, daemonFraction: Double, total: CGFloat) -> Double? {
        guard measured.isFinite, measured > 0, total.isFinite, total > 0 else { return nil }
        guard abs(measured - ideal(fraction: daemonFraction, total: total)) > tolerance else { return nil }
        return fraction(width: measured, total: total)
    }
}
