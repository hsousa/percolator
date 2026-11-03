import CoreGraphics
import Foundation
import PercolatorProtocol

/// The tinted rect a tab drag shows over the region it would land in (#265).
public struct TabDropTint: Equatable, Sendable {
    public let region: LayoutRegion
    public let rect: CGRect
    public let label: String

    public init(region: LayoutRegion, rect: CGRect, label: String) {
        self.region = region
        self.rect = rect
        self.label = label
    }
}

/// Where a tab dropped on a strip would go, and the x (workspace coordinates) of its insertion line's centre.
public struct TabInsertionSlot: Equatable, Sendable {
    /// The tab it lands before; nil = the end.
    public let before: Surface?
    public let x: CGFloat

    public init(before: Surface?, x: CGFloat) {
        self.before = before
        self.x = x
    }
}

/// What the tab drag overlay draws (#265), pure: the app's views only place it. All rects in `TabDropGeometry`'s space.
public enum TabDropPresentation {
    /// The tint's inset from the resulting region's edges.
    public static let tintInset: CGFloat = 4

    /// "Move to Main/Bottom/Side", with " (opens)" when the region is collapsed now (a toggle target always is).
    public static func label(for target: TabDropTarget, in g: TabDropGeometry) -> String {
        let name = switch target.region {
        case .main: "Main"
        case .bottom: "Bottom"
        case .side: "Side"
        }
        return "Move to \(name)" + (opens(target, in: g) ? " (opens)" : "")
    }

    /// The tint for `target`: its resulting region inset; none over a strip (its insertion line shows instead) or with
    /// no target.
    public static func tint(for target: TabDropTarget?, in g: TabDropGeometry) -> TabDropTint? {
        guard let target else { return nil }
        if case .strip = target { return nil }
        let rect = TabDropZone.resultRect(for: target.region, in: g).insetBy(dx: tintInset, dy: tintInset)
        return TabDropTint(region: target.region, rect: rect, label: label(for: target, in: g))
    }

    /// The slot under `pointerX` in a strip whose tabs (in order, workspace frames) are `tabs`: before the first tab
    /// whose midpoint is right of the pointer, else the end. The pinned Home is never a slot (nothing goes before it)
    /// and the dragged `source` tab is skipped. The line sits in the middle of the `gap` between tabs; with no other
    /// tab at `emptyX`.
    public static func insertionSlot(
        pointerX: CGFloat, tabs: [(Surface, CGRect)], source: Surface?, pinned: Surface?, gap: CGFloat, emptyX: CGFloat
    ) -> TabInsertionSlot {
        let others = tabs.filter { $0.0 != source }
        for (surface, frame) in others where surface != pinned && pointerX < frame.midX {
            return TabInsertionSlot(before: surface, x: frame.minX - gap / 2)
        }
        guard let last = others.last else { return TabInsertionSlot(before: nil, x: emptyX) }
        return TabInsertionSlot(before: nil, x: last.1.maxX + gap / 2)
    }

    private static func opens(_ target: TabDropTarget, in g: TabDropGeometry) -> Bool {
        if case .toggle = target { return true }
        return switch target.region {
        case .main: false
        case .bottom: g.bottom == nil
        case .side: g.side == nil
        }
    }
}
