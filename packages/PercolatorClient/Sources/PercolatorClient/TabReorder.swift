import Foundation
import PercolatorProtocol

/// Turns a drag-to-reorder drop (the moved tab ids and the tab they were dropped before, or the end) into layout ops.
public enum TabReorder {
    public static func ops(moving ids: [String], before beforeID: String?, in region: LayoutRegion, surfaces: [Surface]) -> [LayoutOp] {
        let moving = ids.compactMap { id in surfaces.first { $0.id == id } }
        guard !moving.isEmpty else { return [] }
        // The daemon applies the ops in order as one batch, each removing its tab and inserting at the index in what remains,
        // so every index is computed against the list as the previous ops left it.
        var current = surfaces
        var ops: [LayoutOp] = []
        for surface in moving {
            current.removeAll { $0 == surface }
            let index = beforeID.flatMap { id in current.firstIndex { $0.id == id } } ?? current.count
            current.insert(surface, at: index)
            ops.append(.moveTab(surface, to: region, at: index))
        }
        return ops
    }
}
