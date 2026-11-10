import CoreGraphics
import Foundation

/// Zoom and pan of the simulator picture (#292), pure and AppKit-free. `scale` is relative to fit (1 = the device
/// fitted in the pane, as without zoom); `offset` pans in pane points. The device group is drawn scaled by `scale` about
/// the pane's centre, then moved by `offset` (`apply`). `content` is the device body at fit in pane coordinates (the
/// group's displayed body): pans stop where it would leave a gap at a pane edge, and a side that fits stays centred.
/// Every operation returns a clamped value; hostile inputs (non-finite, non-positive) leave it unchanged, a degenerate
/// area or content gives `.fit`.
struct SimulatorZoom: Equatable, Sendable {
    private(set) var scale: CGFloat = 1
    private(set) var offset: CGSize = .zero

    static let fit = SimulatorZoom()
    /// Actual size on a large pane can be smaller than fit.
    static let minScale: CGFloat = 0.25
    static let maxScale: CGFloat = 8
    /// What Zoom In / Zoom Out step through.
    static let steps: [CGFloat] = [1, 1.5, 2, 3, 4, 6, 8]
    private static let epsilon: CGFloat = 1e-6

    var isFit: Bool { self == .fit }
    /// Zoomed past fit: scroll and drags pan instead of reaching the device.
    var pans: Bool { scale > 1 + Self.epsilon }

    /// A point drawn at `point` at fit, drawn now (pane coordinates).
    func apply(_ point: CGPoint, area: CGSize) -> CGPoint {
        let centre = CGPoint(x: area.width / 2, y: area.height / 2)
        return CGPoint(x: centre.x + (point.x - centre.x) * scale + offset.width,
                       y: centre.y + (point.y - centre.y) * scale + offset.height)
    }

    func apply(_ rect: CGRect, area: CGSize) -> CGRect {
        let origin = apply(rect.origin, area: area)
        return CGRect(x: origin.x, y: origin.y, width: rect.width * scale, height: rect.height * scale)
    }

    /// The point drawn at `point` now, where it is drawn at fit.
    func invert(_ point: CGPoint, area: CGSize) -> CGPoint {
        let centre = CGPoint(x: area.width / 2, y: area.height / 2)
        return CGPoint(x: centre.x + (point.x - offset.width - centre.x) / scale,
                       y: centre.y + (point.y - offset.height - centre.y) / scale)
    }

    /// `newScale` (clamped to `minScale...maxScale`) with the point under `anchor` (pane coordinates) kept there.
    func zoomed(to newScale: CGFloat, anchor: CGPoint, content: CGRect, area: CGSize) -> Self {
        guard newScale.isFinite, newScale > 0, anchor.x.isFinite, anchor.y.isFinite else { return self }
        let under = invert(anchor, area: area)
        let clampedScale = min(max(newScale, Self.minScale), Self.maxScale)
        let centre = CGPoint(x: area.width / 2, y: area.height / 2)
        var next = Self(scale: clampedScale, offset: .zero)
        next.offset = CGSize(width: anchor.x - centre.x - (under.x - centre.x) * clampedScale,
                             height: anchor.y - centre.y - (under.y - centre.y) * clampedScale)
        return next.clamped(content: content, area: area)
    }

    /// A pinch: the scale times `factor`.
    func zoomed(by factor: CGFloat, anchor: CGPoint, content: CGRect, area: CGSize) -> Self {
        guard factor.isFinite, factor > 0 else { return self }
        return zoomed(to: scale * factor, anchor: anchor, content: content, area: area)
    }

    /// Zoom In: the next step above, about the pane's centre (from below fit: fit).
    func zoomedIn(content: CGRect, area: CGSize) -> Self {
        let next = Self.steps.first { $0 > scale + Self.epsilon } ?? Self.maxScale
        return zoomed(to: next, anchor: Self.centre(area), content: content, area: area)
    }

    /// Zoom Out: the step below, about the pane's centre; reaching fit drops the pan. Below fit: unchanged.
    func zoomedOut(content: CGRect, area: CGSize) -> Self {
        guard pans else { return self }
        let next = Self.steps.last { $0 < scale - Self.epsilon } ?? 1
        return zoomed(to: next, anchor: Self.centre(area), content: content, area: area)
    }

    /// Actual Size: `scale` (`actualSizeScale`) about the pane's centre; nil (no usable size) = fit.
    func actualSize(scale: CGFloat?, content: CGRect, area: CGSize) -> Self {
        guard let scale else { return .fit }
        return Self.fit.zoomed(to: scale, anchor: Self.centre(area), content: content, area: area)
    }

    /// Moves the drawing by `delta` pane points (a drag or scroll), clamped.
    func panned(by delta: CGSize, content: CGRect, area: CGSize) -> Self {
        guard delta.width.isFinite, delta.height.isFinite else { return self }
        var next = self
        next.offset = CGSize(width: offset.width + delta.width, height: offset.height + delta.height)
        return next.clamped(content: content, area: area)
    }

    /// Per axis: content wider than the pane covers it (no gap at either edge); narrower is centred. At (or below) fit
    /// the offset is whatever centres the content (0 for a centred group).
    func clamped(content: CGRect, area: CGSize) -> Self {
        guard Self.isUsable(area), Self.isUsable(content.size), content.minX.isFinite, content.minY.isFinite,
              scale.isFinite, offset.width.isFinite, offset.height.isFinite else { return .fit }
        var next = self
        let drawn = apply(content, area: area)
        next.offset.width += Self.correction(min: drawn.minX, max: drawn.maxX, extent: area.width)
        next.offset.height += Self.correction(min: drawn.minY, max: drawn.maxY, extent: area.height)
        if abs(next.scale - 1) < Self.epsilon, abs(next.offset.width) < Self.epsilon, abs(next.offset.height) < Self.epsilon {
            return .fit
        }
        return next
    }

    /// The scale at which one device pixel covers one screen pixel: `screenAtFit` = the screen's drawn size at fit
    /// (points), `pixels` = its pixel size in the same orientation, `displayScale` = screen pixels per point. nil for
    /// unusable sizes.
    static func actualSizeScale(screenAtFit: CGSize, pixels: CGSize, displayScale: CGFloat) -> CGFloat? {
        guard isUsable(screenAtFit), isUsable(pixels), displayScale.isFinite, displayScale > 0 else { return nil }
        let pointsPerPixel = screenAtFit.width / pixels.width
        let scale = 1 / displayScale / pointsPerPixel
        return scale.isFinite && scale > 0 ? scale : nil
    }

    /// Whether the picture area's own drag or pinch takes a gesture: not one STARTING over the (visible) screen, which
    /// is the touch layer's (the device's drag; its own pinch), so it is never applied twice; one under way keeps going.
    static func areaGestureApplies(start: CGPoint, screen: CGRect, ongoing: Bool) -> Bool {
        ongoing || !screen.contains(start)
    }

    private static func correction(min low: CGFloat, max high: CGFloat, extent: CGFloat) -> CGFloat {
        if high - low <= extent { return extent / 2 - (low + high) / 2 }
        if low > 0 { return -low }
        if high < extent { return extent - high }
        return 0
    }

    private static func centre(_ area: CGSize) -> CGPoint { CGPoint(x: area.width / 2, y: area.height / 2) }

    private static func isUsable(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }
}
