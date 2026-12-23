import CoreGraphics
import Foundation
import PercolatorProtocol
import QuartzCore

/// How a foldable (iPhone Duo) is drawn folding (#292), pure and AppKit-free; Device Hub is the model. Open, the inner
/// screen's long side is split at its middle (the hinge); both halves tilt about it toward the viewer, half the bend
/// each (`bends`), unshaded. Closing, the moving half (`Geometry.movingHalf`: the one drawn on the left, or on top,
/// like a book) swings all the way over (180°, its back drawn black past upright) while the other flattens, then the
/// cover is drawn in its place; opening is the reverse. A partly open hinge settles at a shallow bend
/// (`maxRestingBend`), not the true angle: a real 90° seen head-on would show the panel edge-on. The drawn screen follows the hinge at once; while the worker still lights the other screen (its report
/// lags up to seconds) the picture is `isPending` (dimmed and blurred, input waits).
enum SimulatorFold {
    /// The deepest bend a partly open device is drawn at.
    static let maxRestingBend: Double = 30
    /// With no lit screen reported, below this hinge angle the cover is assumed (SpringBoard swaps below ~20° closing).
    static let coverBelow: Double = 20
    /// The hinge at (within a degree of) a pose end: closed draws the cover, open the inner screen, before the worker
    /// reports the swap. Anywhere between, the lit screen decides (SpringBoard's own swap points: a screen drawn ahead
    /// of a swap that never comes would stay pending, its input gated, for good).
    static let poseTolerance: Double = 1
    /// The inner screen's picture turn relative to the cover's (clockwise): the cover upright (0) opens to a landscape
    /// inner screen at 270. Only a stand-in while the drawn screen is not lit yet.
    static let innerTurnFromCover = 270
    /// A full swing (open <-> closed), as Device Hub.
    static let swingDuration: TimeInterval = 0.8
    /// The shortest bend animation.
    static let minDuration: TimeInterval = 0.25
    /// The moving panel's blur at full speed (points).
    static let maxBlur: CGFloat = 8
    /// Bounds of the closed stack's size change.
    static let maxClosedScale: CGFloat = 4
    /// The viewer's distance in units of the body's long side (perspective strength).
    static let viewerDistance: CGFloat = 3
    /// How far (points) the stationary half is drawn on under the moving one (`Geometry.drawnRect`): a full pixel at
    /// `SimulatorZoom.minScale` on a 1x display.
    static let seamOverlap: CGFloat = 4

    /// What is drawn: the screen and the moving panel's bend (0 = flat, 180 = folded over; the cover is always 180).
    struct Drawn: Equatable, Sendable {
        var screen: SimulatorFrameScreen
        var bend: Double
    }

    /// One step from the current drawing to a new one: `set` jumps (no animation), `animate` eases the bend.
    enum Step: Equatable, Sendable {
        case set(Drawn)
        case animate(bend: Double, duration: TimeInterval)
    }

    /// What the device should be drawn as; nil without a state or for a device that doesn't fold. At a pose end the
    /// hinge decides (closed: cover, open: inner, `poseTolerance`); in between the lit screen, else the hinge against
    /// `coverBelow`; an unknown hinge leaves it to the lit screen, else closed (as the frame pick).
    static func target(_ state: SimulatorDeviceState?) -> Drawn? {
        guard let state, state.foldable == true else { return nil }
        let lit = litScreen(state)
        let hinge = state.hinge.flatMap { $0.isFinite ? min(max($0, 0), 180) : nil }
        let screen: SimulatorFrameScreen
        switch hinge {
        case nil: screen = lit ?? .cover
        case let angle? where angle <= poseTolerance: screen = .cover
        case let angle? where angle >= 180 - poseTolerance: screen = .inner
        case let angle?: screen = lit ?? (angle < coverBelow ? .cover : .inner)
        }
        guard screen == .inner else { return Drawn(screen: .cover, bend: 180) }
        let open = (hinge ?? 180) >= 180 - poseTolerance
        return Drawn(screen: .inner, bend: open ? 0 : min(180 - (hinge ?? 180), maxRestingBend))
    }

    /// The worker lights the other screen than the one drawn (it hasn't caught up with the hinge yet).
    static func isPending(_ state: SimulatorDeviceState?, drawn: SimulatorFrameScreen) -> Bool {
        guard let state, let lit = litScreen(state) else { return false }
        return lit != drawn
    }

    /// The steps from `from` (nil: nothing drawn yet) to `to`. Closing: swing to 180, then the cover. Opening: the inner
    /// screen folded (180), then swing open. Same screen: ease the bend. No previous drawing or Reduce Motion: jump.
    static func plan(from: Drawn?, to: Drawn, reduceMotion: Bool) -> [Step] {
        guard let from, !reduceMotion else { return [.set(to)] }
        guard from != to else { return [] }
        switch (from.screen, to.screen) {
        case (.inner, .inner): return [.animate(bend: to.bend, duration: duration(from: from.bend, to: to.bend))]
        case (.inner, _): return [.animate(bend: 180, duration: duration(from: from.bend, to: 180)), .set(to)]
        case (_, .inner):
            return [.set(Drawn(screen: .inner, bend: 180)), .animate(bend: to.bend, duration: duration(from: 180, to: to.bend))]
        default: return [.set(to)]
        }
    }

    /// The device state and attachment as drawn for `screen`: the frame pick follows it (`litScreen = screen`). While
    /// the other screen is still lit, its turn is the one it was last lit at (`known`, `remember`), else derived from the
    /// lit one's (`innerTurnFromCover`), and the picture size
    /// is the drawn screen's frame opening (aspect only; the attachment stays without that frame). A non-foldable is
    /// returned unchanged.
    static func drawnState(_ state: SimulatorDeviceState?, attachment: SimulatorAttached?, screen: SimulatorFrameScreen,
                           known: [SimulatorFrameScreen: Int] = [:]) -> (SimulatorDeviceState?, SimulatorAttached?) {
        guard var drawn = state, drawn.foldable == true else { return (state, attachment) }
        let pending = isPending(drawn, drawn: screen)
        drawn.litScreen = screen
        guard pending else { return (drawn, attachment) }
        let turn = screen == .inner ? innerTurnFromCover : 360 - innerTurnFromCover
        drawn.orientationDegrees = known[screen] ?? (drawn.orientationDegrees + turn) % 360
        guard var sized = attachment, let frame = drawn.frames?.first(where: { $0.screen == screen }),
              frame.screenRect.width.isFinite, frame.screenRect.height.isFinite,
              frame.screenRect.width > 0, frame.screenRect.height > 0 else { return (drawn, attachment) }
        // The opening is in points; any multiple keeps the aspect, 4 keeps it to within a quarter point.
        sized.width = Int((frame.screenRect.width * 4).rounded())
        sized.height = Int((frame.screenRect.height * 4).rounded())
        return (drawn, sized)
    }

    /// `known` with the lit screen's current turn (a foldable whose lit screen is known; anything else unchanged).
    static func remember(_ known: [SimulatorFrameScreen: Int], _ state: SimulatorDeviceState?) -> [SimulatorFrameScreen: Int] {
        guard let state, state.foldable == true, let lit = litScreen(state) else { return known }
        var next = known
        next[lit] = state.orientationDegrees
        return next
    }

    private static func litScreen(_ state: SimulatorDeviceState) -> SimulatorFrameScreen? {
        state.litScreen.flatMap { $0 == .main ? nil : $0 }
    }

    private static func duration(from: Double, to: Double) -> TimeInterval {
        max(minDuration, swingDuration * abs(to - from) / 180)
    }

    // MARK: Geometry

    /// The inner screen's fold in the device group's upright coordinates.
    struct Geometry: Equatable, Sendable {
        /// `horizontal`: the hinge is a horizontal line (a portrait screen); `vertical`: a vertical one.
        enum Axis: Equatable, Sendable { case horizontal, vertical }

        var body: CGRect
        var screen: CGRect
        /// The upright top (horizontal) or left (vertical) half swings; else the other one.
        var movesFirst = true

        init(body: CGRect, screen: CGRect, movesFirst: Bool = true) {
            self.body = body
            self.screen = screen
            self.movesFirst = movesFirst
        }

        /// The upright layout's fold for a group turned `degrees` (clockwise): the moving half is the one then drawn on
        /// the left, or on top. nil for an empty layout.
        init?(_ layout: SimulatorFrameLayout, degrees: Int) {
            guard layout.screen.width > 0, layout.screen.height > 0, layout.body.width > 0, layout.body.height > 0 else { return nil }
            self.init(body: layout.body, screen: layout.screen)
            // The first half's direction from the hinge, turned a quarter clockwise (y down) per turn: (x, y) -> (-y, x).
            var direction = axis == .horizontal ? CGPoint(x: 0, y: -1) : CGPoint(x: -1, y: 0)
            for _ in 0..<SimulatorInputMapping.quarterTurns(degrees) { direction = CGPoint(x: -direction.y, y: direction.x) }
            movesFirst = direction.x + direction.y < 0
        }

        /// Across the screen's long side.
        var axis: Axis { screen.height >= screen.width ? .horizontal : .vertical }
        /// The hinge line's y (horizontal) or x (vertical): the screen's middle.
        var hinge: CGFloat { axis == .horizontal ? screen.midY : screen.midX }

        /// The body's part that swings shut (`movesFirst`).
        var movingHalf: CGRect { movesFirst ? firstHalf : secondHalf }
        var stationaryHalf: CGRect { movesFirst ? secondHalf : firstHalf }

        func rect(_ half: Half) -> CGRect { half == .moving ? movingHalf : stationaryHalf }

        /// The part of the body `half` is drawn from at the fold's `bend`. The halves can't just meet at the hinge: off
        /// the pixel grid both edges are antialiased and what is behind the device shows as a line. The stationary half
        /// goes on `seamOverlap` under the moving one, shrinking to nothing as that swings upright and uncovers it.
        func drawnRect(_ half: Half, bend: Double) -> CGRect {
            let rect = rect(half)
            guard half == .stationary else { return rect }
            let overlap = SimulatorFold.seamOverlap * max(0, CGFloat(cos(SimulatorFold.bends(bend).moving * .pi / 180)))
            let shift = movesFirst ? overlap : 0
            return switch axis {
            case .horizontal: CGRect(x: rect.minX, y: rect.minY - shift, width: rect.width, height: rect.height + overlap)
            case .vertical: CGRect(x: rect.minX - shift, y: rect.minY, width: rect.width + overlap, height: rect.height)
            }
        }

        /// The half an upright point is on (the hinge line counts as the second).
        func half(of point: CGPoint) -> Half {
            let first = axis == .horizontal ? point.y < hinge : point.x < hinge
            return first == movesFirst ? .moving : .stationary
        }

        /// Above (horizontal) or left of (vertical) the hinge.
        private var firstHalf: CGRect {
            switch axis {
            case .horizontal: CGRect(x: body.minX, y: body.minY, width: body.width, height: hinge - body.minY)
            case .vertical: CGRect(x: body.minX, y: body.minY, width: hinge - body.minX, height: body.height)
            }
        }

        private var secondHalf: CGRect {
            switch axis {
            case .horizontal: CGRect(x: body.minX, y: hinge, width: body.width, height: body.maxY - hinge)
            case .vertical: CGRect(x: hinge, y: body.minY, width: body.maxX - hinge, height: body.height)
            }
        }
    }

    enum Half: Equatable, Sendable { case moving, stationary }

    /// Each half's tilt for the fold's `bend`: half each up to `maxRestingBend`; past it the stationary half's share
    /// goes back to the moving one, so at 180 the moving half lies over a flat stationary one.
    static func bends(_ bend: Double) -> (moving: Double, stationary: Double) {
        guard bend.isFinite else { return (0, 0) }
        let bend = min(max(bend, 0), 180)
        let stationary = bend <= maxRestingBend ? bend / 2 : maxRestingBend / 2 * (180 - bend) / (180 - maxRestingBend)
        return (bend - stationary, stationary)
    }

    /// `half`'s projection (row-vector `CATransform3D`, the view's own coordinates) tilted `bend` degrees: turned about
    /// the hinge so its far edge comes toward the viewer, in perspective about the hinge's middle.
    static func transform(_ geometry: Geometry, bend: Double, half: Half = .moving) -> CATransform3D {
        let angle = (bend.isFinite ? min(max(bend, 0), 180) : 0) * .pi / 180
        let cosine = CGFloat(cos(angle))
        // The first half's far edge is at -d, the second's at +d: opposite turns bring both toward the viewer.
        let sine = CGFloat(sin(angle)) * ((half == .moving) == geometry.movesFirst ? 1 : -1)
        var rotation = CATransform3DIdentity
        let centre: CGPoint
        switch geometry.axis {
        case .horizontal:
            // (0, -d, 0) -> (0, -d cos, d sin): the far edge comes toward the viewer (+z).
            rotation.m22 = cosine; rotation.m23 = -sine; rotation.m32 = sine; rotation.m33 = cosine
            centre = CGPoint(x: geometry.body.midX, y: geometry.hinge)
        case .vertical:
            rotation.m11 = cosine; rotation.m13 = -sine; rotation.m31 = sine; rotation.m33 = cosine
            centre = CGPoint(x: geometry.hinge, y: geometry.body.midY)
        }
        var perspective = CATransform3DIdentity
        let distance = viewerDistance * max(geometry.body.width, geometry.body.height)
        if distance.isFinite, distance > 0 { perspective.m34 = -1 / distance }
        var result = CATransform3DMakeTranslation(-centre.x, -centre.y, 0)
        result = CATransform3DConcat(result, rotation)
        result = CATransform3DConcat(result, perspective)
        return CATransform3DConcat(result, CATransform3DMakeTranslation(centre.x, centre.y, 0))
    }

    /// Where `point` (on the flat plane) is drawn under `transform`; nil behind the viewer.
    static func project(_ point: CGPoint, _ transform: CATransform3D) -> CGPoint? {
        let t = transform
        let x = point.x * t.m11 + point.y * t.m21 + t.m41
        let y = point.x * t.m12 + point.y * t.m22 + t.m42
        let w = point.x * t.m14 + point.y * t.m24 + t.m44
        guard w > 1e-9, x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: x / w, y: y / w)
    }

    /// The flat-plane point drawn at `point` under `transform` (the inverse homography); nil when singular.
    static func unproject(_ point: CGPoint, _ transform: CATransform3D) -> CGPoint? {
        let t = transform
        // Column form: (X, Y, W) = H · (x, y, 1).
        let a = t.m11, b = t.m21, c = t.m41
        let d = t.m12, e = t.m22, f = t.m42
        let g = t.m14, h = t.m24, i = t.m44
        let det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
        guard det.isFinite, abs(det) > 1e-12 else { return nil }
        let px = point.x, py = point.y
        // Adjugate rows times (px, py, 1).
        let x = (e * i - f * h) * px + (c * h - b * i) * py + (b * f - c * e)
        let y = (f * g - d * i) * px + (a * i - c * g) * py + (c * d - a * f)
        let w = (d * h - e * g) * px + (b * g - a * h) * py + (a * e - b * d)
        guard abs(w) > 1e-12 else { return nil }
        let result = CGPoint(x: x / w, y: y / w)
        return result.x.isFinite && result.y.isFinite ? result : nil
    }

    // MARK: Look

    /// The black laid over a panel tilted `bend`: none while its screen faces the viewer (Device Hub), solid past
    /// upright (its back).
    static func shade(bend: Double) -> Double {
        bend.isFinite && bend > 90 ? 1 : 0
    }

    /// The moving panel's blur: only while it is away from where it is going (`target`), full `maxBlur` 30° out.
    static func blur(bend: Double, target: Double) -> CGFloat {
        guard bend.isFinite, target.isFinite else { return 0 }
        return maxBlur * CGFloat(min(1, abs(bend - target) / 30))
    }

    /// Past upright the folded stack moves (upright coordinates) and scales so it ends where, and as large as, the cover
    /// is drawn: the stationary half's centre on the body's, at `closedScale`. Nothing moves at or below 90°.
    static func travel(_ geometry: Geometry, bend: Double, closedScale: CGFloat) -> (offset: CGSize, scale: CGFloat) {
        guard bend.isFinite, closedScale.isFinite, closedScale > 0 else { return (.zero, 1) }
        let progress = CGFloat(min(max((bend - 90) / 90, 0), 1))
        guard progress > 0 else { return (.zero, 1) }
        let half = geometry.stationaryHalf
        let offset = CGSize(width: (geometry.body.midX - half.midX) * progress, height: (geometry.body.midY - half.midY) * progress)
        return (offset, 1 + (closedScale - 1) * progress)
    }

    /// The scale that draws the stationary half (in a group drawn at `innerScale`) as large as the cover's body (drawn
    /// at `coverScale`), by long side; 1 for unusable sizes, within `1 / maxClosedScale...maxClosedScale`.
    static func closedScale(geometry: Geometry, innerScale: CGFloat, coverBody: CGSize, coverScale: CGFloat) -> CGFloat {
        let half = geometry.stationaryHalf.size
        let halfLong = max(half.width, half.height) * innerScale
        let coverLong = max(coverBody.width, coverBody.height) * coverScale
        guard halfLong.isFinite, coverLong.isFinite, halfLong > 0, coverLong > 0 else { return 1 }
        return min(max(coverLong / halfLong, 1 / maxClosedScale), maxClosedScale)
    }
}

/// The inner screen's fold as drawn (#292): its geometry (upright), the fold's bend (animated) and the scale the
/// closed stack ends at (`SimulatorFold.closedScale`).
struct SimulatorFoldLook: Equatable {
    var geometry: SimulatorFold.Geometry
    var bend: Double
    var closedScale: CGFloat = 1
}
