import PercolatorProtocol

/// Which way the sidebar's list slides when its space changes (#1581): towards the new space's place in the strip,
/// whatever changed it.
public struct SpaceTravel: Equatable, Sendable {
    /// 1 = to a space after the last one, -1 = before; nil = no travel (the first one shown, another host, no spaces).
    public private(set) var step: Int?

    private var shown: SpaceID?
    /// Where `shown` was when last seen: a removed space's neighbour is on the side it left.
    private var position = 0

    public init() {}

    /// `space` is shown now, among `order`. Repeating it changes nothing.
    public mutating func show(_ space: SpaceID?, in order: [SpaceID]) {
        let last = shown
        let from = last.flatMap(order.firstIndex(of:)) ?? position
        let to = space.flatMap(order.firstIndex(of:))
        shown = space
        position = to ?? 0
        guard space != last else { return }
        guard let last, let space, let to, last.host == space.host else { return step = nil }
        step = to >= from ? 1 : -1
    }
}
