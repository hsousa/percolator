import Foundation
import PercolatorProtocol

/// Turns a drag-to-reorder drop (the moved tab ids and the tab they were dropped before, or the end) into layout ops.
public enum TabReorder {
    /// `pinned`: a tab that stays first (the home's Home tab, which the daemon refuses to move): it is never moved, and
    /// nothing is placed before it while it leads the list.
    public static func ops(
        moving ids: [String], before beforeID: String?, in region: LayoutRegion, surfaces: [Surface], pinned: Surface? = nil
    ) -> [LayoutOp] {
        let moving = ids.compactMap { id in surfaces.first { $0.id == id } }.filter { $0 != pinned }
        guard !moving.isEmpty else { return [] }
        // The daemon applies the ops in order as one batch, each removing its tab and inserting at the index in what remains,
        // so every index is computed against the list as the previous ops left it.
        var current = surfaces
        var ops: [LayoutOp] = []
        for surface in moving {
            current.removeAll { $0 == surface }
            var index = beforeID.flatMap { id in current.firstIndex { $0.id == id } } ?? current.count
            if let pinned, current.first == pinned { index = max(index, 1) }
            current.insert(surface, at: index)
            ops.append(.moveTab(surface, to: region, at: index))
        }
        return ops
    }
}
