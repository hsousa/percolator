import CoreGraphics
import PercolatorProtocol

/// The side region's width: the session's `sideFraction` of the workspace, never narrower than `minimum` and always
/// leaving the main column `minimumMain` (the panel's minimum wins in a window too narrow for both).
enum SideRegionWidth {
    static let minimum: CGFloat = 220
    static let minimumMain: CGFloat = 320

    static func width(fraction: Double, total: CGFloat) -> CGFloat {
        guard total.isFinite, total > 0 else { return minimum }
        return max(minimum, min(total * fraction, total - minimumMain))
    }

    /// How close (points) a dragged divider must come to the default position to snap onto it.
    static let snapDistance: CGFloat = 8

    /// `fraction`, or the default when the divider it puts is within `snapDistance` of the default's (#820).
    static func snapped(_ fraction: Double, total: CGFloat) -> Double {
        guard total.isFinite, total > 0 else { return fraction }
        let offset = abs(fraction - SessionLayout.defaultSideFraction) * Double(total)
        return offset <= Double(snapDistance) ? SessionLayout.defaultSideFraction : fraction
    }

    /// The fraction a divider dragged to `x` (from the workspace's leading edge) gives, clamped to the daemon's range.
    static func fraction(forDragX x: CGFloat, total: CGFloat) -> Double {
        guard total.isFinite, total > 0 else { return SessionLayout.defaultSideFraction }
        let range = SessionLayout.fractionRange
        return min(max(Double((total - x) / total), range.lowerBound), range.upperBound)
    }
}
