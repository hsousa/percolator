import SwiftUI

/// Sizing of the sidebar footer. Pure.
public enum SidebarFooterMetrics {
    /// Account row grid: mark | label (fills) | bar | percent.
    public static let markWidth: CGFloat = 14
    public static let barWidth: CGFloat = 64
    public static let percentWidth: CGFloat = 32
    public static let columnSpacing: CGFloat = 8
    public static let barHeight: CGFloat = 5

    /// The footer takes at most this share of the sidebar's height.
    public static let maxFraction: CGFloat = 0.45
    /// The session list always keeps at least this much.
    public static let minListHeight: CGFloat = 132

    /// The footer's height for `content` in a sidebar `sidebar` tall: its content, capped at `maxFraction` of the
    /// sidebar and so the list keeps `minListHeight`; never negative.
    public static func height(content: CGFloat, sidebar: CGFloat) -> CGFloat {
        min(content, max(0, min(sidebar * maxFraction, sidebar - minListHeight)))
    }
}
