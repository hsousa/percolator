import Foundation

/// The pinned transcript sliding to its new bottom as content lands (#233) instead of snapping: each frame closes a
/// share of the distance left (exponential, `timeConstant`), so a chunk landing mid-slide only moves the target and
/// the motion never restarts. Never more than `maxLag` behind: a tall landing snaps to that far above the bottom
/// first. Only down: content shrinking under it ends the slide at the new bottom. Pure: offsets on the scroll axis
/// (0 = top), times as `Duration`s since any origin.
struct ScrollFollow: Equatable {
    /// The distance left shrinks to 1/e per this: 100 pt settles in ≈ 0.2 s, `maxLag` in ≈ 0.25 s.
    static let timeConstant = Duration.milliseconds(40)
    /// The furthest the view trails the bottom.
    static let maxLag = 200.0
    /// Closer than this: there.
    static let snap = 0.5

    /// Where the slide goes (the bottom offset); nil: not sliding.
    private(set) var target: Double?
    private var lastFrame: Duration?
    /// Where the slide last put the view.
    private var placed: Double?

    var isSliding: Bool { target != nil }

    /// The bottom moved to `bottom` with the view at `position`: slides there from now. Returns where the view
    /// should be at once (`position`, or `maxLag` above the bottom when further behind; the bottom when it is above
    /// the view or within `snap`: no slide).
    mutating func follow(to bottom: Double, from position: Double, at now: Duration) -> Double {
        guard bottom - position > Self.snap else {
            stop()
            return bottom
        }
        if target == nil { lastFrame = now }
        target = bottom
        let offset = max(position, bottom - Self.maxLag)
        placed = offset
        return offset
    }

    /// The offset the pin judges (`TranscriptPin`): the target while the view is where the slide put it or below (a
    /// slide trailing the bottom, or the person scrolling down, is following), else `position` (scrolled up from it).
    func pinOffset(_ position: Double) -> Double {
        guard let target, let placed, position >= placed - Self.snap else { return position }
        return max(position, target)
    }

    /// A frame at `now` with the view at `position`: the next offset, and whether the slide is over.
    mutating func frame(position: Double, at now: Duration) -> (offset: Double, done: Bool) {
        guard let target else { return (position, true) }
        let elapsed = max(.zero, now - (lastFrame ?? now))
        lastFrame = now
        let share = 1 - exp(-(elapsed / Self.timeConstant))
        let next = min(target, max(position, position + (target - position) * share))
        // A step under `snap` is one the scroll view ignores (`scroll(to:)`): the view would never move again.
        if target - next <= Self.snap || (next > position && next - position < Self.snap) || position > target {
            stop()
            return (target, true)
        }
        placed = next
        return (next, false)
    }

    mutating func stop() {
        target = nil
        lastFrame = nil
        placed = nil
    }
}

/// Times for the text motions (#233), as `Duration`s since an origin, read off a clock (tests inject `ManualClock`).
enum MotionTime {
    /// `clock`'s time since now.
    static func elapsed(on clock: some Clock<Duration>) -> () -> Duration {
        let origin = clock.now
        return { origin.duration(to: clock.now) }
    }
}
