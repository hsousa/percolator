import CoreGraphics
import Foundation
import PercolatorProtocol

/// Pane point -> touch point (#292), pure and AppKit-free: the inverse of how the picture is drawn. A pane point
/// (the framed picture area's coordinates) goes back through the zoom (`SimulatorZoom.invert`), the device group's
/// turn and scale (to upright group coordinates), the fold (a point on either bent half unprojected to the flat point it
/// shows), and is normalised in the upright screen, then turned to the DISPLAYED orientation the worker takes.
struct SimulatorHitMap: Equatable {
    /// The inner screen's bend the touch maps through (nil or 0: flat).
    struct Fold: Equatable {
        var geometry: SimulatorFold.Geometry
        var bend: Double
    }

    var group: SimulatorDeviceGroup
    var zoom: SimulatorZoom
    var area: CGSize
    var fold: Fold?

    /// The screen as drawn in the pane (zoomed; may reach past the pane).
    var screenRect: CGRect { zoom.apply(group.displayed(group.upright.screen), area: area) }

    /// The part of `screenRect` inside the pane: where the touch layer sits (it never covers the bars outside).
    var visibleScreenRect: CGRect {
        let visible = screenRect.intersection(CGRect(origin: .zero, size: area))
        return visible.isNull ? .zero : visible
    }

    var isBent: Bool { (fold?.bend ?? 0) > 0 }

    /// Where a rect of the screen (normalised, displayed orientation) is drawn in the pane: `devicePoint`'s inverse. On a bent
    /// foldable the box around it on its tilted halves; nil behind the viewer.
    func drawnRect(of rect: CGRect) -> CGRect? {
        let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)].compactMap(drawnPoint)
        guard corners.count == 4 else { return nil }
        let xs = corners.map(\.x).sorted(), ys = corners.map(\.y).sorted()
        return CGRect(x: xs[0], y: ys[0], width: xs[3] - xs[0], height: ys[3] - ys[0])
    }

    private func drawnPoint(_ point: CGPoint) -> CGPoint? {
        let (u, v): (CGFloat, CGFloat) = switch SimulatorInputMapping.quarterTurns(group.degrees) {
        case 1: (point.y, 1 - point.x)
        case 2: (1 - point.x, 1 - point.y)
        case 3: (1 - point.y, point.x)
        default: (point.x, point.y)
        }
        let screen = group.upright.screen
        var upright = CGPoint(x: screen.minX + u * screen.width, y: screen.minY + v * screen.height)
        if let fold, fold.bend > 0 {
            let half = fold.geometry.half(of: upright)
            let bends = SimulatorFold.bends(fold.bend)
            let transform = SimulatorFold.transform(fold.geometry, bend: half == .moving ? bends.moving : bends.stationary, half: half)
            guard let tilted = SimulatorFold.project(upright, transform) else { return nil }
            upright = tilted
        }
        return zoom.apply(group.displayed(CGRect(origin: upright, size: .zero)), area: area).origin
    }

    /// The frame's pressable buttons as drawn in the pane (#1371), each cut to the pane (one zoomed out of it is left
    /// out). None while the inner screen is drawn bent: its halves tilt, so the flat rects would miss the drawn buttons.
    var buttons: [SimulatorFrameLayout.Button] {
        if let fold, fold.bend > 0 { return [] }
        let pane = CGRect(origin: .zero, size: area)
        return group.upright.buttons.compactMap { button in
            let visible = zoom.apply(group.displayed(button.rect), area: area).intersection(pane)
            return visible.isNull || visible.isEmpty ? nil : .init(button: button.button, rect: visible)
        }
    }

    /// The frame button drawn at `point` (pane coordinates), if any.
    func button(at point: CGPoint) -> SimulatorButton? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        return buttons.first { $0.rect.contains(point) }?.button
    }

    /// Normalised 0...1 in the displayed orientation; nil off the screen (on the bezel, in a gap the bent panel leaves,
    /// non-finite input). `clamping` (an open drag) pulls an off-screen point to the screen's edge instead.
    func devicePoint(_ point: CGPoint, clamping: Bool) -> CGPoint? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        guard var upright = group.upright(zoom.invert(point, area: area)) else { return nil }
        if let fold, fold.bend > 0 {
            // Each half is tilted its own share (`SimulatorFold.bends`); a point is on the half drawn there.
            let half = fold.geometry.half(of: upright)
            let bends = SimulatorFold.bends(fold.bend)
            let tilt = half == .moving ? bends.moving : bends.stationary
            if tilt > 0 {
                let transform = SimulatorFold.transform(fold.geometry, bend: tilt, half: half)
                guard let flat = SimulatorFold.unproject(upright, transform) else { return nil }
                // A point whose flat source lies across the hinge is in no part of that half.
                guard fold.geometry.half(of: flat) == half || clamping else { return nil }
                upright = flat
            }
        }
        let screen = group.upright.screen
        guard screen.width > 0, screen.height > 0 else { return nil }
        var u = (upright.x - screen.minX) / screen.width
        var v = (upright.y - screen.minY) / screen.height
        // The edge itself is on the screen (rounding through the transforms lands a hair either side of it).
        let edge = -1e-6...(1 + 1e-6)
        guard clamping || (edge.contains(u) && edge.contains(v)) else { return nil }
        u = SimulatorInputMapping.unit(u)
        v = SimulatorInputMapping.unit(v)
        return switch SimulatorInputMapping.quarterTurns(group.degrees) {
        case 1: CGPoint(x: 1 - v, y: u)
        case 2: CGPoint(x: 1 - u, y: 1 - v)
        case 3: CGPoint(x: v, y: 1 - u)
        default: CGPoint(x: u, y: v)
        }
    }
}

extension SimulatorDeviceGroup {
    /// The upright (group) point drawn at `point` (the inverse of `displayed`); nil for a degenerate scale.
    func upright(_ point: CGPoint) -> CGPoint? {
        let scale = scale
        guard scale.isFinite, scale > 0 else { return nil }
        let centre = CGPoint(x: upright.body.width / 2, y: upright.body.height / 2)
        let x = (point.x - available.width / 2) / scale, y = (point.y - available.height / 2) / scale
        let (dx, dy): (CGFloat, CGFloat) = switch SimulatorInputMapping.quarterTurns(degrees) {
        case 1: (y, -x)
        case 2: (-x, -y)
        case 3: (-y, x)
        default: (x, y)
        }
        return CGPoint(x: centre.x + dx, y: centre.y + dy)
    }
}
