import CoreGraphics
import Foundation
import PercolatorProtocol

/// One finger over a remote page on iOS (#444): what `TouchGestureTracker`'s pointer phases mean for a web page, which
/// takes mouse and wheel input only. Pure; positions are page fractions, `time` the touch's timestamp (seconds).
///
/// - Tap (lifted inside `slop`, before `holdDelay`): a left click where it went down; quick taps nearby count up to a
///   triple click. A tap that stops a glide only stops it.
/// - Drag (past `slop` before `holdDelay`): wheel events anchored where it went down, the content following the
///   finger; lifted while still moving fast, the page glides on (`glide(dt:)`, slowing like a scroll view).
/// - Hold (`holdDelay`), lifted without moving: a right click. Hold then drag: a left-button drag (text selection,
///   sliders).
/// - `cancel` (a pinch began, the system took the touch): an open drag lets go where it was; nothing else is sent.
/// - While `picks` (notes mode, #1647): a tap, however long, goes to `takePick()` instead of the page and every drag scrolls.
/// Two-finger pinch/pan is the tracker's (local zoom), never the page's.
struct BrowserTouchInput: Sendable {
    /// View points a finger may wander and still tap.
    static let slop: CGFloat = 10
    static let holdDelay: TimeInterval = 0.5
    /// Between the previous click's up and the next down, and how far apart, for a double/triple click.
    static let multiClickInterval: TimeInterval = 0.35
    static let multiClickDistance: CGFloat = 24
    /// A lift glides only when the finger moved this fast (points/s) within `flickWindow` of lifting.
    static let glideMinSpeed: CGFloat = 60
    static let flickWindow: TimeInterval = 0.1
    /// The glide stops below this speed (points/s); speed decays by `glideDecay` per millisecond (a scroll view's).
    static let glideStopSpeed: CGFloat = 20
    static let glideDecay: Double = 0.998

    private enum Mode: Sendable {
        case idle
        case pending(start: CGPoint, time: TimeInterval, stoppedGlide: Bool)
        case scrolling(anchor: CGPoint, last: CGPoint, lastTime: TimeInterval, velocity: CGVector)
        case dragging(last: CGPoint)
    }

    private struct Click: Sendable {
        let point: CGPoint
        let time: TimeInterval
        let count: Int
    }

    /// The page as drawn, in view points (zoom included): turns fraction distances into points.
    var pageSize: CGSize
    private var mode = Mode.idle
    private var lastClick: Click?
    /// Glide: anchor (page fraction) and velocity (view points/s of content movement).
    private var gliding: (anchor: CGPoint, velocity: CGVector)?

    private(set) var picks = false
    private var pick: CGPoint?

    init(pageSize: CGSize = .zero) { self.pageSize = pageSize }

    /// A touch open while it changes lets go of the page.
    mutating func setPicks(_ picks: Bool) -> [BrowserRemoteInput] {
        guard picks != self.picks else { return [] }
        self.picks = picks
        pick = nil
        lastClick = nil
        return cancel()
    }

    /// Where the last tap picked, once.
    mutating func takePick() -> CGPoint? {
        defer { pick = nil }
        return pick
    }

    var isGliding: Bool { gliding != nil }

    mutating func pointer(_ phase: TouchGestureTracker.Phase, at fraction: CGPoint, time: TimeInterval) -> [BrowserRemoteInput] {
        switch phase {
        case .down: return down(at: fraction, time: time)
        case .move: return move(to: fraction, time: time)
        case .up: return up(at: fraction, time: time)
        case .cancel: return cancel()
        }
    }

    /// The next glide step after `dt` seconds: one wheel event (none once it stopped).
    mutating func glide(dt: TimeInterval) -> [BrowserRemoteInput] {
        guard let (anchor, velocity) = gliding, dt > 0, dt.isFinite else { return [] }
        let moved = CGVector(dx: velocity.dx * dt, dy: velocity.dy * dt)
        let decay = CGFloat(pow(Self.glideDecay, dt * 1000))
        let slower = CGVector(dx: velocity.dx * decay, dy: velocity.dy * decay)
        gliding = Self.speed(slower) < Self.glideStopSpeed ? nil : (anchor, slower)
        return wheel(at: anchor, points: moved)
    }

    mutating func stopGlide() { gliding = nil }

    private mutating func down(at fraction: CGPoint, time: TimeInterval) -> [BrowserRemoteInput] {
        let stoppedGlide = gliding != nil
        gliding = nil
        // A down while another touch is open can't come from the tracker; an open drag is let go first anyway.
        let ended = cancel()
        mode = .pending(start: fraction, time: time, stoppedGlide: stoppedGlide)
        return ended
    }

    private mutating func move(to fraction: CGPoint, time: TimeInterval) -> [BrowserRemoteInput] {
        switch mode {
        case .idle:
            return []
        case let .pending(start, startTime, _):
            guard distance(start, fraction) >= Self.slop else { return [] }
            if !picks, time - startTime >= Self.holdDelay {
                mode = .dragging(last: fraction)
                return [BrowserRemotePointer.mouse(.down, button: .left, clicks: 1, at: start, modifiers: 0),
                        BrowserRemotePointer.mouse(.move, button: .left, clicks: 0, at: fraction, modifiers: 0)]
            }
            let points = points(from: start, to: fraction)
            let dt = time - startTime
            let velocity = dt > 0 ? CGVector(dx: points.dx / dt, dy: points.dy / dt) : .zero
            mode = .scrolling(anchor: start, last: fraction, lastTime: time, velocity: velocity)
            return wheel(at: start, points: points)
        case let .scrolling(anchor, last, lastTime, velocity):
            let points = points(from: last, to: fraction)
            let dt = time - lastTime
            let newVelocity = dt > 0 ? CGVector(dx: points.dx / dt, dy: points.dy / dt) : velocity
            mode = .scrolling(anchor: anchor, last: fraction, lastTime: time, velocity: newVelocity)
            return wheel(at: anchor, points: points)
        case .dragging:
            mode = .dragging(last: fraction)
            return [BrowserRemotePointer.mouse(.move, button: .left, clicks: 0, at: fraction, modifiers: 0)]
        }
    }

    private mutating func up(at fraction: CGPoint, time: TimeInterval) -> [BrowserRemoteInput] {
        switch mode {
        case .idle:
            return []
        case let .pending(start, startTime, stoppedGlide):
            mode = .idle
            if picks {
                if !stoppedGlide { pick = start }
                return []
            }
            if time - startTime >= Self.holdDelay {
                lastClick = nil
                return click(.right, count: 1, at: start)
            }
            // The tap only stopped a glide (a scroll view's): no click on what passed under the finger.
            guard !stoppedGlide else { lastClick = nil; return [] }
            let count = lastClick.map { previous in
                startTime - previous.time <= Self.multiClickInterval && distance(previous.point, start) <= Self.multiClickDistance
                    ? min(previous.count + 1, 3) : 1
            } ?? 1
            lastClick = Click(point: start, time: time, count: count)
            return click(.left, count: count, at: start)
        case let .scrolling(anchor, _, lastTime, velocity):
            mode = .idle
            lastClick = nil
            if time - lastTime <= Self.flickWindow, Self.speed(velocity) >= Self.glideMinSpeed {
                gliding = (anchor, velocity)
            }
            return []
        case .dragging:
            mode = .idle
            lastClick = nil
            return [BrowserRemotePointer.mouse(.up, button: .left, clicks: 1, at: fraction, modifiers: 0)]
        }
    }

    private mutating func cancel() -> [BrowserRemoteInput] {
        defer { mode = .idle }
        switch mode {
        case let .dragging(last):
            lastClick = nil
            return [BrowserRemotePointer.mouse(.up, button: .left, clicks: 1, at: last, modifiers: 0)]
        case .pending, .scrolling:
            lastClick = nil
            return []
        case .idle:
            return []
        }
    }

    private func click(_ button: BrowserRemoteInput.Button, count: Int, at point: CGPoint) -> [BrowserRemoteInput] {
        [BrowserRemotePointer.mouse(.down, button: button, clicks: count, at: point, modifiers: 0),
         BrowserRemotePointer.mouse(.up, button: button, clicks: count, at: point, modifiers: 0)]
    }

    /// A content movement in view points as one wheel event (page fractions; none for no movement or no page).
    private func wheel(at anchor: CGPoint, points: CGVector) -> [BrowserRemoteInput] {
        guard pageSize.width > 0, pageSize.height > 0 else { return [] }
        let delta = CGSize(width: points.dx / pageSize.width, height: points.dy / pageSize.height)
        return BrowserRemotePointer.wheel(at: anchor, delta: delta, modifiers: 0).map { [$0] } ?? []
    }

    private func points(from a: CGPoint, to b: CGPoint) -> CGVector {
        CGVector(dx: (b.x - a.x) * pageSize.width, dy: (b.y - a.y) * pageSize.height)
    }

    /// View points between two page fractions (0 without a page: a finger then only taps).
    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { Self.speed(points(from: a, to: b)) }

    private static func speed(_ vector: CGVector) -> CGFloat { hypot(vector.dx, vector.dy) }
}
