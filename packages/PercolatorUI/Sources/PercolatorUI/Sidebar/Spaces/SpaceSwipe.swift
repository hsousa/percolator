import CoreGraphics

/// A sideways two-finger swipe over the sidebar (#1581): which scroll events are its own, how far it has gone and how
/// fast it ends. Pure: the host feeds a gesture's events in order. The direction is decided once, near the start:
/// anything not clearly sideways is the list's for good, so a swipe never fights vertical scrolling. What it does to the
/// lists: `SpacePages`.
public struct SpaceSwipe: Sendable {
    /// Where an event is in its gesture. `other`: a wheel without phases, fingers resting.
    public enum Stage: Sendable { case began, changed, ended, cancelled, momentum, other }

    /// What the fingers do to the lists; `dx` = how far the content has moved since the swipe began (left < 0).
    public enum Pan: Equatable, Sendable {
        case start(dx: CGFloat)
        case move(dx: CGFloat)
        /// Fingers up, `velocity` in points per second.
        case end(dx: CGFloat, velocity: CGFloat)
        case cancel
    }

    public enum Verdict: Equatable, Sendable {
        /// The list's.
        case pass
        /// Not decided yet: keep the event back.
        case hold
        /// The list's after all: give it the events kept back, then this one.
        case release
        /// The swipe's; nil = nothing more comes of it (its momentum).
        case take(Pan?)
    }

    /// How far (points, both axes) a gesture goes before its direction is read.
    static let decisionDistance: CGFloat = 4
    /// The end's velocity is the last events' this long before it (seconds): fingers that rest before lifting have none.
    static let velocityWindow = 0.1

    private enum State {
        /// The list's (or none), its momentum too.
        case passing
        case deciding(dx: CGFloat, dy: CGFloat)
        case taking(dx: CGFloat)
        /// Fingers up after a taken swipe: its momentum is swallowed.
        case coasting
    }

    private var state = State.passing
    private var began = 0.0
    private var moves: [(time: Double, dx: CGFloat)] = []

    public init() {}

    /// `time` in seconds (the event's). `isAllowed` is read when a gesture begins: over the sidebar, no drag in flight.
    public mutating func handle(
        _ stage: Stage, dx: CGFloat, dy: CGFloat, at time: Double, isAllowed: @autoclosure () -> Bool
    ) -> Verdict {
        switch stage {
        case .other: return .pass
        case .momentum:
            if case .coasting = state { return .take(nil) }
            return .pass
        case .began:
            guard isAllowed() else {
                state = .passing
                return .pass
            }
            state = .deciding(dx: 0, dy: 0)
            began = time
            moves = []
        case .changed, .ended, .cancelled: break
        }
        moves.removeAll { $0.time < time - Self.velocityWindow }
        moves.append((time, dx))
        let ends = stage == .ended || stage == .cancelled
        switch state {
        case .passing, .coasting: return .pass
        case .deciding(let x, let y):
            let x = x + dx, y = y + dy
            if ends {
                state = .passing
                return .release
            }
            guard abs(x) + abs(y) >= Self.decisionDistance else {
                state = .deciding(dx: x, dy: y)
                return .hold
            }
            guard abs(x) > 2 * abs(y) else {
                state = .passing
                return .release
            }
            state = .taking(dx: x)
            return .take(.start(dx: x))
        case .taking(let x):
            guard ends else {
                state = .taking(dx: x + dx)
                return .take(.move(dx: x + dx))
            }
            state = .coasting
            return .take(stage == .cancelled ? .cancel : .end(dx: x + dx, velocity: velocity(at: time)))
        }
    }

    private func velocity(at time: Double) -> CGFloat {
        // A flick can be shorter than the window; the floor keeps one event from counting as a leap.
        let span = max(min(time - began, Self.velocityWindow), 0.03)
        return moves.reduce(0) { $0 + $1.dx } / span
    }
}
