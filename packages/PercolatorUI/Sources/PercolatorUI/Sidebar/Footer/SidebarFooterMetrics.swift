import SwiftUI

/// Sizing of the sidebar footer. Pure.
public enum SidebarFooterMetrics {
    /// Account row grid: mark | label (fills) | 5-hour bar | weekly bar (#364: bars only).
    public static let markWidth: CGFloat = 14
    public static let barWidth: CGFloat = 56
    public static let columnSpacing: CGFloat = 8
    public static let barHeight: CGFloat = 5

    /// The footer takes at most this share of the sidebar's height.
    public static let maxFraction: CGFloat = 0.45
    /// The session list always keeps at least this much.
    public static let minListHeight: CGFloat = 132

    /// The providers' scroll height for `content` over a queue card `queue` tall, in a sidebar `sidebar` tall: the
    /// content, capped so both stay within `maxFraction` of the sidebar and the list keeps `minListHeight`. The queue
    /// card never shrinks or scrolls (#1378); never negative.
    public static func providersHeight(content: CGFloat, queue: CGFloat, sidebar: CGFloat) -> CGFloat {
        min(content, max(0, min(sidebar * maxFraction, sidebar - minListHeight) - queue))
    }
}
