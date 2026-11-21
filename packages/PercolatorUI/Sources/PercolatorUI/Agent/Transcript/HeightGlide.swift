import Foundation

/// A pinned transcript keeping its bottom through an animated height change (an expansion toggled, #885): the rows
/// slide to their new frames over `duration` on `curve`, and the view glides from where it was to the new bottom on the
/// same curve, frame by frame, so nothing on screen jumps. AppKit-free (`TranscriptTable+Glide` drives it).
///
/// A collapse ends with a shorter document than the view's start allows: the clip view would clamp at once. `extra` is
/// the height the bottom spacer needs meanwhile (view position minus the real bottom); the table holds the most a glide
/// needed until it ends.
struct HeightGlide: Equatable {
    /// The rows' timing function too (`CAMediaTimingFunction(controlPoints:)`): ease-out.
    static let curve = (x1: 0.0, y1: 0.0, x2: 0.58, y2: 1.0)
    /// Closer than this to the end of the curve: done.
    static let snap = 0.5

    private(set) var start: Double?
    private var began = Duration.zero
    private var duration = Duration.zero
    /// Where the glide last put the view.
    private(set) var placed: Double?

    var isGliding: Bool { start != nil }

    /// Glides from `position` (where the view is now) over `duration` from `now`.
    mutating func begin(from position: Double, duration: Duration, at now: Duration) {
        start = position
        began = now
        self.duration = duration
        placed = position
    }

    /// A frame at `now` with the real bottom (no extra) at `bottom`: where the view goes, the spacer's extra height that
    /// keeps that reachable, and whether the glide is over (then the view is at `bottom`, extra 0).
    mutating func frame(bottom: Double, at now: Duration) -> (offset: Double, extra: Double, done: Bool) {
        guard let start, duration > .zero else {
            stop()
            return (bottom, 0, true)
        }
        let progress = min(1, max(0, (now - began) / duration))
        let offset = start + (bottom - start) * Self.ease(progress)
        if progress >= 1 || abs(bottom - offset) < Self.snap {
            stop()
            return (bottom, 0, true)
        }
        placed = offset
        return (offset, max(0, offset - bottom), false)
    }

    /// The offset the pin judges (`TranscriptPin`): the bottom while the view is where the glide put it or below (on its
    /// way there, or the person scrolling down), else `position` (scrolled up from it).
    func pinOffset(_ position: Double, bottom: Double) -> Double {
        guard let placed, position >= placed - Self.snap else { return position }
        return max(position, bottom)
    }

    mutating func stop() {
        start = nil
        placed = nil
    }

    /// `curve` at `x` in 0...1: the cubic Bézier's y where its x is `x` (Newton's method, bisection when it stalls).
    static func ease(_ x: Double) -> Double {
        guard x > 0 else { return 0 }
        guard x < 1 else { return 1 }
        let (x1, y1, x2, y2) = curve
        func bezier(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t
        }
        func slope(_ t: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * x1 + 6 * u * t * (x2 - x1) + 3 * t * t * (1 - x2)
        }
        var t = x
        for _ in 0 ..< 8 {
            let error = bezier(t, x1, x2) - x
            if abs(error) < 1e-7 { return bezier(t, y1, y2) }
            let d = slope(t)
            guard abs(d) > 1e-6 else { break }
            t -= error / d
        }
        var low = 0.0, high = 1.0
        t = x
        for _ in 0 ..< 40 {
            let value = bezier(t, x1, x2)
            if abs(value - x) < 1e-7 { break }
            if value < x { low = t } else { high = t }
            t = (low + high) / 2
        }
        return bezier(t, y1, y2)
    }
}
