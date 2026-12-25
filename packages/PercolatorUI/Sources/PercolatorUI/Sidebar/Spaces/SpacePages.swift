import CoreGraphics
import PercolatorProtocol

/// The sidebar's lists on a sideways track, one per space (#1581): which are on it, and where the view is along it, in
/// pages. At rest only the shown one is on it; those near it in the strip are built and parked, so a swipe has a list to
/// move from its first frame. A swipe moves the view with the fingers and lets it go to a neighbour or back; any other
/// switch puts the new list beside the shown one, on its side of the strip (`SpaceTravel`), and goes there. Pure: the
/// host draws it, animates `position` where told to and calls `prepare` when idle.
public struct SpacePages: Equatable, Sendable {
    public struct Page: Identifiable, Hashable, Sendable {
        /// Nil: a daemon without spaces.
        public let id: SpaceID?
        /// Its place on the track; nil: parked, built but out of sight.
        public fileprivate(set) var slot: Int?
    }

    public private(set) var pages: [Page] = []
    /// The slot in view, between two while it moves.
    public private(set) var position: CGFloat = 0

    /// How much of a page an end gives way to a swipe with nothing beyond it.
    static let give: CGFloat = 0.15
    /// How long (seconds) a swipe goes on at the speed it ends with, to tell where it lands.
    static let glide: CGFloat = 0.25
    /// How far from the shown space lists stay built: two, so a second quick flick has one too.
    static let reach = 2

    private struct Place: Equatable {
        let id: SpaceID?
        let slot: Int
    }

    private var shown: Place?
    private var order: [SpaceID] = []
    private var travel = SpaceTravel()
    /// Where the view was when the swipe in progress began.
    private var panned: CGFloat?
    /// Fingers hold the view: false once they lift, and once another switch took over.
    public var isPanning: Bool { panned != nil }

    public init() {}

    /// What to draw for `space` among `order`: never a page of a space that is gone, or of the host before.
    public func drawn(_ space: SpaceID?, in order: [SpaceID]) -> [Page] {
        let known = pages.filter { page in page.id == space || page.id.map(order.contains) == true }
        guard known.allSatisfy({ $0.slot == nil }) else { return known }
        // Nothing left to show: its own, where the shown one is.
        return known.filter { $0.id != space } + [Page(id: space, slot: shown?.slot ?? 0)]
    }

    /// `space` is shown now, among `order`. True: go to `position` animated; else it is just there. Ends a swipe.
    public mutating func show(_ space: SpaceID?, in order: [SpaceID]) -> Bool {
        travel.show(space, in: order)
        self.order = order
        guard shown == nil || shown?.id != space else {
            dropFar()
            return false
        }
        panned = nil
        let slot = shown?.slot ?? 0
        guard shown != nil, let step = travel.step else {
            place(space, on: slot)
            settle()
            return false
        }
        // Still on the track from the last slide: back to it there.
        place(space, on: pages.first { $0.id == space }?.slot ?? slot + step)
        return true
    }

    /// The fingers have moved the content by `dx` in a view of `width`; `start` = where the view is as they touch down
    /// (it may still be on its way), nil after that.
    public mutating func pan(by dx: CGFloat, width: CGFloat, start: CGFloat?, in order: [SpaceID]) {
        if let start { panned = start }
        guard let panned, let shown, width > 0 else { return }
        // Content moving left brings in the next space, as pages do. One space per swipe.
        let places = max(-1, min(1, -dx / width))
        let step = places < 0 ? -1 : 1
        if places != 0, let neighbour = neighbour(step, in: order) {
            add(neighbour, on: shown.slot + step)
            position = panned + places
        } else {
            position = panned + CGFloat(step) * Self.give * (1 - 1 / (abs(places) / Self.give * 0.55 + 1))
        }
        position = max(CGFloat(shown.slot - 1), min(CGFloat(shown.slot + 1), position))
    }

    /// Fingers up: the space to show now (`position` is its already), nil = back to the shown one.
    public mutating func endPan(by dx: CGFloat, velocity: CGFloat, width: CGFloat, in order: [SpaceID]) -> SpaceID? {
        guard panned != nil, width > 0 else { return nil }
        cancelPan()
        let reached = max(-width, min(width, dx))
        let lands = reached + velocity * Self.glide
        // A flick back is no way to the other side.
        guard reached != 0, lands * reached > 0, abs(lands) >= width / 2, let target = neighbour(reached < 0 ? 1 : -1, in: order) else { return nil }
        _ = show(target, in: order)
        return target
    }

    /// Back to the shown one.
    public mutating func cancelPan() {
        guard panned != nil, let shown else { return }
        panned = nil
        position = CGFloat(shown.slot)
    }

    /// The view has arrived: only the shown list stays on the track.
    public mutating func settle() {
        guard panned == nil else { return }
        for index in pages.indices where pages[index].id != shown?.id { pages[index].slot = nil }
        dropFar()
    }

    /// Parks the nearest list that isn't built yet; false when all in reach are. One at a time: each takes a moment.
    public mutating func prepare() -> Bool {
        guard let at = shown?.id.flatMap(order.firstIndex(of:)) else { return false }
        let near = (1...Self.reach).flatMap { [at + $0, at - $0] }.filter(order.indices.contains).map { order[$0] }
        guard let next = near.first(where: { id in !pages.contains { $0.id == id } }) else { return false }
        pages.append(Page(id: next, slot: nil))
        return true
    }

    /// Parked lists out of reach go.
    private mutating func dropFar() {
        let at = shown?.id.flatMap(order.firstIndex(of:))
        pages.removeAll { page in
            guard page.slot == nil else { return false }
            guard let at, let index = page.id.flatMap(order.firstIndex(of:)) else { return true }
            return abs(index - at) > Self.reach
        }
    }

    private mutating func place(_ space: SpaceID?, on slot: Int) {
        shown = Place(id: space, slot: slot)
        add(space, on: slot)
        position = CGFloat(slot)
    }

    /// On its slot, instead of whatever a slide left there. In place: a parked list is moved, never made again.
    private mutating func add(_ space: SpaceID?, on slot: Int) {
        for index in pages.indices where pages[index].slot == slot && pages[index].id != space { pages[index].slot = nil }
        if let index = pages.firstIndex(where: { $0.id == space }) {
            pages[index].slot = slot
        } else {
            pages.append(Page(id: space, slot: slot))
        }
    }

    private func neighbour(_ step: Int, in order: [SpaceID]) -> SpaceID? {
        guard let at = shown?.id.flatMap(order.firstIndex(of:)), order.indices.contains(at + step) else { return nil }
        return order[at + step]
    }
}
