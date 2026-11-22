import PercolatorProtocol

/// A tab's "Move to Main / Bottom / Side" context-menu items (#265): the regions it can move to, in that order. Each
/// item runs the same move as a drop (`TabMove.ops`).
public enum TabMoveMenu {
    /// Every region but the one `surface` is in; none when it isn't open in `layout` (closed meanwhile).
    public static func items(surface: Surface, in layout: SessionLayout) -> [LayoutRegion] {
        guard let current = layout.region(of: surface) else { return [] }
        return LayoutRegion.allCases.filter { $0 != current }
    }
}
