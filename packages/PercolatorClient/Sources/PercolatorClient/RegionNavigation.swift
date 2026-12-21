import CoreGraphics
import PercolatorProtocol

/// Which way a focus command (⌃⌘ + arrow, #1502) goes from the focused region.
public enum RegionDirection: Hashable, Sendable, CaseIterable {
    case left, right, up, down
}

/// Where the focus commands go, and which region a view or a click belongs to (#1502). `cards`: the visible regions'
/// rects, all in one space; the gutters between them belong to none.
public enum RegionNavigation {
    /// The region beside `region` that way (main and bottom share the column left of the side); nil when none is there, it
    /// is hidden, or it has no tab to focus.
    public static func neighbour(of region: LayoutRegion, _ direction: RegionDirection, in layout: SessionLayout) -> LayoutRegion? {
        let target: LayoutRegion? = switch (region, direction) {
        case (.main, .right), (.bottom, .right): .side
        case (.main, .down): .bottom
        case (.side, .left), (.bottom, .up): .main
        default: nil
        }
        guard let target, !layout.isCollapsed(target), !layout.surfaces(in: target).isEmpty else { return nil }
        return target
    }

    public static func region(at point: CGPoint, in cards: [LayoutRegion: CGRect]) -> LayoutRegion? {
        cards.first { $0.value.contains(point) }?.key
    }

    /// The region whose card holds all of a view's visible `rect` (1 pt of rounding allowed); nil for a view spanning more
    /// than one card (the window's content) or out of sight (empty).
    public static func region(holding rect: CGRect, in cards: [LayoutRegion: CGRect]) -> LayoutRegion? {
        guard !rect.isEmpty else { return nil }
        return cards.first { $0.value.insetBy(dx: -1, dy: -1).contains(rect) }?.key
    }
}
