import Foundation
import PercolatorProtocol

/// Plans a tab move between regions (drag or context menu) as one atomic `layout.apply` batch.
public enum TabMove {
    /// Ops moving `surface` (open in any region of `layout`) to `region`, before `before` (nil = end).
    /// Same region → `TabReorder.ops`. Appends `.setCollapsed(region, false)` when the target is bottom/side and collapsed,
    /// then `.setCollapsed(source, true)` when the move empties a bottom/side source (`TabClose.emptiedRegion`; main never).
    /// [] when: surface not open in layout, surface == pinned, `before == surface`, or same-region no-op.
    public static func ops(
        moving surface: Surface, to region: LayoutRegion, before: Surface?, in layout: SessionLayout, pinned: Surface?
    ) -> [LayoutOp] {
        guard let source = layout.region(of: surface), surface != pinned, before != surface else { return [] }
        let target = layout.surfaces(in: region)
        if source == region {
            let ops = TabReorder.ops(moving: [surface.id], before: before?.id, in: region, surfaces: target, pinned: pinned)
            return isNoOp(ops, on: target) ? [] : ops
        }
        var index = before.flatMap { target.firstIndex(of: $0) } ?? target.count
        if let pinned, target.first == pinned { index = max(index, 1) }
        var ops: [LayoutOp] = [.moveTab(surface, to: region, at: index)]
        if region != .main, layout.isCollapsed(region) { ops.append(.setCollapsed(region, false)) }
        if let emptied = TabClose.emptiedRegion(removing: surface, from: layout) { ops.append(.setCollapsed(emptied, true)) }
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
    /// `.closeTab(surface)`, then `.setCollapsed(region, true)` when it is the only tab of a shown bottom/side region.
    /// [] when `surface` is not open in `layout`.
    public static func ops(closing surface: Surface, in layout: SessionLayout) -> [LayoutOp] {
        guard layout.region(of: surface) != nil else { return [] }
        var ops: [LayoutOp] = [.closeTab(surface)]
        if let emptied = emptiedRegion(removing: surface, from: layout) { ops.append(.setCollapsed(emptied, true)) }
        return ops
    }

    /// The bottom/side region `surface` is the only tab of (shown, not collapsed): taking it away empties it, so it
    /// collapses. nil for main (never collapses), a region with other tabs, or a surface not in `layout`.
    public static func emptiedRegion(removing surface: Surface, from layout: SessionLayout) -> LayoutRegion? {
        guard let region = layout.region(of: surface), region != .main, !layout.isCollapsed(region),
              layout.surfaces(in: region) == [surface] else { return nil }
        return region
    }
}
