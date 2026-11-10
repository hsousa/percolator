import CoreGraphics
import Observation
import PercolatorProtocol

/// The docked inspector's share of a browser tab pane's height (#417): per-client view state, never the daemon's;
/// remembered per tab in memory (`BrowserInspectorSplits`). Heights below the minimums give way proportionally.
public enum BrowserInspectorSplit {
    public static let defaultFraction = 0.4
    public static let fractionRange = 0.1 ... 0.9
    public static let minPane: CGFloat = 80
    public static let dividerThickness: CGFloat = 6
    /// One arrow-key (VoiceOver increment/decrement) step.
    public static let step = 0.05

    public static func clamp(_ fraction: Double) -> Double {
        guard fraction.isFinite else { return defaultFraction }
        return min(max(fraction, fractionRange.lowerBound), fractionRange.upperBound)
    }

    /// The inspector's height in a pane `total` high (divider included): `fraction` of the rest, leaving each side at
    /// least `minPane` when there is room for both.
    public static func inspectorHeight(fraction: Double, total: CGFloat) -> CGFloat {
        let available = max(total - dividerThickness, 0)
        let wanted = available * CGFloat(clamp(fraction))
        guard available >= 2 * minPane else { return wanted }
        return min(max(wanted, minPane), available - minPane)
    }

    /// The fraction a drag leaves: the inspector `height` high in a pane `total` high.
    public static func fraction(inspectorHeight height: CGFloat, total: CGFloat) -> Double {
        let available = total - dividerThickness
        guard available > 0, height.isFinite else { return defaultFraction }
        return clamp(Double(height / available))
    }
}

/// Each tab's inspector split while the app runs (`HostScope.browserInspectorSplits`). In memory only: a closed tab's
/// entry is one number, gone at quit.
@MainActor @Observable
public final class BrowserInspectorSplits {
    private var fractions: [BrowserTabID: Double] = [:]

    public init() {}

    public func fraction(for tab: BrowserTabID) -> Double { fractions[tab] ?? BrowserInspectorSplit.defaultFraction }

    public func set(_ fraction: Double, for tab: BrowserTabID) { fractions[tab] = BrowserInspectorSplit.clamp(fraction) }
}
