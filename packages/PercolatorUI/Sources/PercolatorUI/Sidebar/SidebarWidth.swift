import CoreGraphics

/// The Mac sidebar's width (#1560): what a window shows for the width it kept, and what a drag of the divider asks for.
public enum SidebarWidth {
    public static let standard: CGFloat = 260
    /// The least fits the window's buttons and the sidebar's own in the toolbar above it.
    public static let range: ClosedRange<CGFloat> = 250...400

    /// What a narrow window leaves the detail at least.
    public static let leastDetail: CGFloat = 320

    public enum Drag: Equatable, Sendable {
        case width(CGFloat)
        /// Dragged well past the least width: the sidebar hides, as a native one does.
        case collapse
    }

    /// `stored` as shown: nil (never dragged) and a number that is none are the standard width, any other in `range`.
    public static func shown(_ stored: Double?) -> CGFloat {
        guard let stored, stored.isFinite else { return standard }
        return bounded(stored)
    }

    /// The divider dragged to `x` from the window's leading edge.
    public static func drag(to x: CGFloat) -> Drag { x < range.lowerBound / 2 ? .collapse : .width(bounded(x)) }

    /// `width` in a window `total` wide (0: not laid out yet): narrower, down to the least, before the detail gets too little.
    public static func fitting(_ width: CGFloat, in total: CGFloat) -> CGFloat {
        total > 0 ? max(range.lowerBound, min(width, total - leastDetail)) : width
    }

    public static func bounded(_ width: CGFloat) -> CGFloat { min(max(width, range.lowerBound), range.upperBound) }
}
