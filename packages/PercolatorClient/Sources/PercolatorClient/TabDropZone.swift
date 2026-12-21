import CoreGraphics
import Foundation
import PercolatorProtocol

/// What a dragged tab would drop onto.
public enum TabDropTarget: Hashable, Sendable {
    /// `area` = a collapsed region's would-be rect (`TabDropZone.areaRect`): a drop there opens it.
    case toggle(LayoutRegion), tabBar(LayoutRegion), area(LayoutRegion), body(LayoutRegion)

    public var region: LayoutRegion {
        switch self {
        case .toggle(let r), .tabBar(let r), .area(let r), .body(let r): r
        }
    }
}

/// Rects of the workspace, all in one coordinate space (the workspace container, toolbar included).
/// `bottom`/`side` non-nil = region visible (not collapsed); toggles non-nil only when that region is collapsed.
/// `resultBottom`/`resultSide` = where the region would sit once opened (default size): a collapsed region's drop area.
public struct TabDropGeometry: Sendable {
    public let main: CGRect
    public let bottom: CGRect?
    public let side: CGRect?
    public let resultBottom: CGRect
    public let resultSide: CGRect
    public let stripHeight: CGFloat
    public let bottomToggle: CGRect?
    public let sideToggle: CGRect?
    public let container: CGRect

    public init(
        main: CGRect, bottom: CGRect?, side: CGRect?, resultBottom: CGRect, resultSide: CGRect, stripHeight: CGFloat,
        bottomToggle: CGRect?, sideToggle: CGRect?, container: CGRect
    ) {
        self.main = main
        self.bottom = bottom
        self.side = side
        self.resultBottom = resultBottom
        self.resultSide = resultSide
        self.stripHeight = stripHeight
        self.bottomToggle = bottomToggle
        self.sideToggle = sideToggle
        self.container = container
    }
}

/// Pure hit test. Priority: toggle > tab bar (visible regions) > collapsed region area (side before bottom, so the side
/// owns the shared bottom-trailing corner) > body.
public enum TabDropZone {
    public static func target(at point: CGPoint, in g: TabDropGeometry) -> TabDropTarget? {
        guard g.container.contains(point) else { return nil }
        if let rect = g.sideToggle, rect.contains(point) { return .toggle(.side) }
        if let rect = g.bottomToggle, rect.contains(point) { return .toggle(.bottom) }
        for (region, rect) in visible(g) where tabBarRect(of: rect, g).contains(point) { return .tabBar(region) }
        for region in [LayoutRegion.side, .bottom] {
            if let area = areaRect(for: region, in: g), area.contains(point) { return .area(region) }
        }
        for (region, rect) in visible(g).reversed() where rect.contains(point) { return .body(region) }
        // The gutter between the main column and the side card (#1501) is the side's, so no strip refuses a drop.
        if let side = g.side, (g.main.maxX..<side.minX).contains(point.x) { return .body(.side) }
        return nil
    }

    /// The visible rect, or the would-be rect for a collapsed region.
    public static func resultRect(for region: LayoutRegion, in g: TabDropGeometry) -> CGRect {
        switch region {
        case .main: g.main
        case .bottom: g.bottom ?? g.resultBottom
        case .side: g.side ?? g.resultSide
        }
    }

    /// Drop area of a collapsed region = the rect it would open at (`resultSide`/`resultBottom`); nil when visible (and
    /// for main). With the side collapsed too, the bottom area stops at the side area (the side owns the corner).
    public static func areaRect(for region: LayoutRegion, in g: TabDropGeometry) -> CGRect? {
        switch region {
        case .main:
            return nil
        case .side:
            return g.side == nil ? g.resultSide : nil
        case .bottom:
            guard g.bottom == nil else { return nil }
            var area = g.resultBottom
            if g.side == nil, g.resultSide.minX < area.maxX, g.resultSide.intersects(area) {
                area.size.width = max(0, g.resultSide.minX - area.minX)
            }
            return area
        }
    }

    private static func visible(_ g: TabDropGeometry) -> [(LayoutRegion, CGRect)] {
        var list: [(LayoutRegion, CGRect)] = [(.main, g.main)]
        if let bottom = g.bottom { list.append((.bottom, bottom)) }
        if let side = g.side { list.append((.side, side)) }
        return list
    }

    private static func tabBarRect(of rect: CGRect, _ g: TabDropGeometry) -> CGRect {
        CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(g.stripHeight, rect.height))
    }
}
