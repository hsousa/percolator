import Foundation
import PercolatorProtocol

/// Plans a tab move between regions (drag or context menu) as one atomic `layout.apply` batch.
public enum TabMove {
    /// Ops moving `surface` (open in any region of `layout`) to `region`, before `before` (nil = end).
    /// Same region → `TabReorder.ops`. Appends `.setCollapsed(region, false)` when the target is bottom/side and collapsed,
    /// then `TabClose.emptying(source)` when the move empties a bottom/side source (`TabClose.emptiedRegion`; main never).
    /// [] when: surface not open in layout, `before == surface`, or same-region no-op. A workspace's Overview never moves,
    /// and nothing goes before it: `before` it means right after it.
    public static func ops(
        moving surface: Surface, to region: LayoutRegion, before: Surface?, in layout: SessionLayout
    ) -> [LayoutOp] {
        let target = layout.surfaces(in: region)
        let before = before == .overview ? target.drop { $0 != .overview }.dropFirst().first : before
        guard surface != .overview, let source = layout.region(of: surface), before != surface else { return [] }
        if source == region {
            let ops = TabReorder.ops(moving: [surface.id], before: before?.id, in: region, surfaces: target)
            return isNoOp(ops, on: target) ? [] : ops
        }
        let index = before.flatMap { target.firstIndex(of: $0) } ?? target.count
        var ops: [LayoutOp] = [.moveTab(surface, to: region, at: index)]
        if region != .main, layout.isCollapsed(region) { ops.append(.setCollapsed(region, false)) }
        if let emptied = TabClose.emptiedRegion(removing: surface, from: layout) { ops += TabClose.emptying(emptied) }
        return ops
    }

    /// True when applying `ops` (remove, then insert at the index in what remains) leaves `list` unchanged.
    private static func isNoOp(_ ops: [LayoutOp], on list: [Surface]) -> Bool {
        var current = list
        for case .moveTab(let surface, _, let index) in ops {
            current.removeAll { $0 == surface }
            current.insert(surface, at: min(max(index ?? current.count, 0), current.count))
        }
        return current == list
    }
}

/// Plans closing a tab (close button, Close Tab, middle click) as one atomic `layout.apply` batch (#265).
public enum TabClose {
    /// `.closeTab(surface)`, then `emptying(region)` when it is the only tab of a shown bottom/side region.
    /// [] when `surface` is not open in `layout`, or is a workspace's Overview.
    public static func ops(closing surface: Surface, in layout: SessionLayout) -> [LayoutOp] {
        guard surface != .overview, layout.region(of: surface) != nil else { return [] }
        var ops: [LayoutOp] = [.closeTab(surface)]
        if let emptied = emptiedRegion(removing: surface, from: layout) { ops += emptying(emptied) }
        return ops
    }

    /// An emptied bottom/side region collapses and drops the size the person dragged it to: the next tab opens it at
    /// its default size (`SessionLayout.defaultBottomFraction`/`defaultSideFraction`). The toggle keeps the size.
    public static func emptying(_ region: LayoutRegion) -> [LayoutOp] {
        switch region {
        case .main: []
        case .bottom: [.setCollapsed(.bottom, true), .setFraction(.bottom, SessionLayout.defaultBottomFraction)]
        case .side: [.setCollapsed(.side, true), .setFraction(.side, SessionLayout.defaultSideFraction)]
        }
    }

    /// The bottom/side region `surface` is the only tab of (shown, not collapsed): taking it away empties it, so it
    /// collapses. nil for main (never collapses), a region with other tabs, or a surface not in `layout`.
    public static func emptiedRegion(removing surface: Surface, from layout: SessionLayout) -> LayoutRegion? {
        guard let region = layout.region(of: surface), region != .main, !layout.isCollapsed(region),
              layout.surfaces(in: region) == [surface] else { return nil }
        return region
    }

    /// `emptying` for every shown bottom/side region that `surfaces` leaving together empty (an agent's tab and its Tasks tab).
    public static func emptying(removing surfaces: Set<Surface>, from layout: SessionLayout) -> [LayoutOp] {
        LayoutRegion.allCases.flatMap { region -> [LayoutOp] in
            let tabs = layout.surfaces(in: region)
            return !tabs.isEmpty && !layout.isCollapsed(region) && surfaces.isSuperset(of: tabs) ? emptying(region) : []
        }
    }

    /// The tab that takes `surface`'s place when it closes while shown: the next one in its region, else the previous,
    /// `closing` ones (their close is on its way) skipped. Nil: none left there.
    public static func neighbour(of surface: Surface, in layout: SessionLayout, closing: Set<Surface> = []) -> Surface? {
        guard let region = layout.region(of: surface) else { return nil }
        let tabs = layout.surfaces(in: region)
        guard let index = tabs.firstIndex(of: surface) else { return nil }
        return tabs[(index + 1)...].first { !closing.contains($0) } ?? tabs[..<index].last { !closing.contains($0) }
    }
}
