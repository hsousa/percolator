#if os(macOS)
import AppKit

/// The drawn sidebar's translucent greys, equal to SwiftUI's `Color.secondary.opacity(x)` in `SidebarTreeLine` and
/// `SidebarSelectionBackground`. The label colour is translucent itself, so the factor multiplies its alpha.
public enum SidebarDrawnColours {
    static let treeLine = AppKitTranscriptColours.opacity(.secondaryLabelColor, SidebarMetrics.treeLineOpacity)
    /// The selected row's fill in an inactive window.
    public static let inactiveSelection = AppKitTranscriptColours.opacity(.secondaryLabelColor, SidebarMetrics.inactiveSelectionOpacity)
}
#endif
