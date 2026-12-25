import PercolatorClient
import PercolatorProtocol

/// The order of a host's spaces without a drag (#1582): Move Left / Move Right. Pure.
public enum SpaceOrder {
    public enum Direction: Sendable { case left, right }

    /// Moves space `id` one place; [] at that end, or for a space that isn't there.
    public static func ops(moving id: SpaceID, _ direction: Direction, in layout: SidebarLayout) -> [SidebarOp] {
        let spaces = layout.spaces.map(\.id)
        guard let from = spaces.firstIndex(of: id) else { return [] }
        let index = direction == .left ? from - 1 : from + 1
        return spaces.indices.contains(index) ? [.moveSpace(id, index: index)] : []
    }
}
