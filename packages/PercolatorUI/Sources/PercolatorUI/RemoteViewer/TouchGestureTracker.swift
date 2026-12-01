import CoreGraphics

/// Touches over a remote picture (#294, the iOS lane viewers' shared input rule; no source types, so the simulator,
/// browser (#444) and screen (#331) viewers share it).
///
/// One finger = one remote pointer (down/move/up, through `map`); a down outside the picture, or while disabled or
/// settling, starts nothing, but an open drag always ends. A second finger lifts the pointer where it was (`cancel`) and
/// pinches (zoom/pan of the local view, in view points) until every finger lifts; a third changes nothing.
@MainActor struct TouchGestureTracker {
    /// `cancel`: the pointer lifted without the finger lifting (a second finger made a pinch, or the system took the
    /// touches). The simulator lifts its touch as for `up`; the browser drops a pending tap.
    enum Phase: Equatable, Sendable { case down, move, up, cancel }

    enum Output: Equatable, Sendable {
        /// A normalised point (0...1 of the picture).
        case pointer(Phase, CGPoint)
        /// View points the pinch's midpoint moved.
        case pan(CGSize)
        /// Factor since the last report, anchored at the midpoint (view points).
        case magnify(CGFloat, CGPoint)
    }

    private enum Mode {
        case idle
        case touch(id: Int, last: CGPoint)
        case pinch(a: Int, b: Int, distance: CGFloat, mid: CGPoint)
        /// A pinch ended with fingers still down: nothing until they all lift.
        case draining
    }

    var isEnabled = false
    var isSettling = false
    /// Answers a view point's normalised point; nil outside the picture unless `clamping`.
    private let map: @MainActor (CGPoint, _ clamping: Bool) -> CGPoint?
    private var fingers: [Int: CGPoint] = [:]
    private var mode = Mode.idle

    init(map: @escaping @MainActor (CGPoint, _ clamping: Bool) -> CGPoint?) {
        self.map = map
    }

    var isTracking: Bool {
        if case .idle = mode { return false }
        return true
    }

    mutating func began(id: Int, at point: CGPoint) -> [Output] {
        fingers[id] = point
        switch mode {
        case let .touch(touchID, last):
            guard fingers.count == 2 else { return [] }
            startPinch(touchID, id)
            return [.pointer(.cancel, last)]
        case .idle:
            if fingers.count == 2, let other = fingers.keys.first(where: { $0 != id }) {
                startPinch(other, id)
                return []
            }
            guard fingers.count == 1, isEnabled, !isSettling, let mapped = map(point, false) else { return [] }
            mode = .touch(id: id, last: mapped)
            return [.pointer(.down, mapped)]
        case .pinch, .draining:
            return []
        }
    }

    /// The fingers one event put down. Two or more at once while nothing runs = a pinch from the start (one at a time
    /// would send the first one's down and up: a tap); otherwise each as `began(id:at:)`.
    mutating func began(_ points: [Int: CGPoint]) -> [Output] {
        let sorted = points.sorted { $0.key < $1.key }
        if case .idle = mode, fingers.isEmpty, sorted.count >= 2 {
            for (id, point) in sorted { fingers[id] = point }
            startPinch(sorted[0].key, sorted[1].key)
            return []
        }
        return sorted.flatMap { began(id: $0.key, at: $0.value) }
    }

    mutating func moved(_ points: [Int: CGPoint]) -> [Output] {
        for (id, point) in points where fingers[id] != nil { fingers[id] = point }
        switch mode {
        case let .touch(id, _):
            guard let point = points[id], let mapped = map(point, true) else { return [] }
            mode = .touch(id: id, last: mapped)
            return [.pointer(.move, mapped)]
        case let .pinch(a, b, distance, mid):
            guard points[a] != nil || points[b] != nil, let pa = fingers[a], let pb = fingers[b] else { return [] }
            let newDistance = Self.distance(pa, pb)
            let newMid = Self.mid(pa, pb)
            mode = .pinch(a: a, b: b, distance: newDistance, mid: newMid)
            var out: [Output] = []
            if distance > 0, newDistance != distance { out.append(.magnify(newDistance / distance, newMid)) }
            if newMid != mid { out.append(.pan(CGSize(width: newMid.x - mid.x, height: newMid.y - mid.y))) }
            return out
        case .idle, .draining:
            return []
        }
    }

    mutating func ended(id: Int, at point: CGPoint) -> [Output] {
        guard fingers.removeValue(forKey: id) != nil else { return [] }
        let rest: Mode = fingers.isEmpty ? .idle : .draining
        switch mode {
        case let .touch(touchID, last) where touchID == id:
            mode = rest
            return [.pointer(.up, map(point, true) ?? last)]
        case let .pinch(a, b, _, _) where a == id || b == id:
            mode = rest
        case .draining:
            mode = rest
        default:
            break
        }
        return []
    }

    /// The system took the touches (a call, a gesture): an open pointer lifts where it last was.
    mutating func cancelAll() -> [Output] {
        defer {
            fingers = [:]
            mode = .idle
        }
        if case let .touch(_, last) = mode { return [.pointer(.cancel, last)] }
        return []
    }

    private mutating func startPinch(_ a: Int, _ b: Int) {
        guard let pa = fingers[a], let pb = fingers[b] else { return }
        mode = .pinch(a: a, b: b, distance: Self.distance(pa, pb), mid: Self.mid(pa, pb))
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
    private static func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
}
