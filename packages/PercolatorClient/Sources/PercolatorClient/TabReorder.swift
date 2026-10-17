import Foundation
import PercolatorProtocol

/// Turns a drag-to-reorder drop (the moved tab ids and the tab they were dropped before, or the end) into layout ops.
public enum TabReorder {
    public static func ops(moving ids: [String], before beforeID: String?, in region: LayoutRegion, surfaces: [Surface]) -> [LayoutOp] {
        let moving = ids.compactMap { id in surfaces.first { $0.id == id } }
        guard !moving.isEmpty else { return [] }
        let movingIDs = Set(moving.map(\.id))
        let remaining = surfaces.filter { !movingIDs.contains($0.id) }
        let start = beforeID.flatMap { id in remaining.firstIndex { $0.id == id } } ?? remaining.count
        return moving.enumerated().map { offset, surface in .moveTab(surface, to: region, at: start + offset) }
    }
}
