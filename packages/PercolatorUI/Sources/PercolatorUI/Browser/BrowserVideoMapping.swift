import CoreGraphics

/// Aspect-fit placement of a remote page's video in a view (#317), plus the view's own zoom: a pinch zooms the video
/// here, never the page. Points are view points with a top-left origin; fractions are of the page (0...1, top-left).
public struct BrowserVideoMapping: Equatable, Sendable {
    public static let zoomRange: ClosedRange<CGFloat> = 1...4

    public var viewSize: CGSize
    public var videoSize: CGSize
    /// `zoomRange`; 1 = the whole page.
    public var zoom: CGFloat = 1
    /// The page fraction at the view's centre while zoomed in (kept so the visible window stays inside the page).
    public var center = CGPoint(x: 0.5, y: 0.5)

    public init(viewSize: CGSize, videoSize: CGSize) {
        self.viewSize = viewSize
        self.videoSize = videoSize
    }

    private var isEmpty: Bool {
        !(videoSize.width > 0 && videoSize.height > 0 && viewSize.width > 0 && viewSize.height > 0)
            || !videoSize.width.isFinite || !videoSize.height.isFinite || !viewSize.width.isFinite || !viewSize.height.isFinite
    }

    /// The unzoomed video rect, letterboxed and centred (`.zero` with an empty view or video).
    public var videoRect: CGRect {
        guard !isEmpty else { return .zero }
        let fit = min(viewSize.width / videoSize.width, viewSize.height / videoSize.height)
        let size = CGSize(width: videoSize.width * fit, height: videoSize.height * fit)
        return CGRect(x: (viewSize.width - size.width) / 2, y: (viewSize.height - size.height) / 2, width: size.width, height: size.height)
    }

    /// Where the whole (zoomed) page video is drawn, in view points; the view clips it to `videoRect`.
    public var displayRect: CGRect {
        let rect = videoRect
        guard rect.width > 0 else { return .zero }
        let width = rect.width * zoom
        let height = rect.height * zoom
        return CGRect(x: rect.minX + (0.5 - center.x * zoom) * rect.width, y: rect.minY + (0.5 - center.y * zoom) * rect.height,
                      width: width, height: height)
    }

    /// View point -> page fraction; nil in the letterbox, with an empty view/video or a non-finite point.
    public func fraction(of point: CGPoint) -> CGPoint? {
        guard let local = local(point), (0...1).contains(local.x), (0...1).contains(local.y) else { return nil }
        return page(local)
    }

    /// Like `fraction(of:)` but a point in the letterbox is pinned to the nearest page edge (a drag or button release
    /// that left the video still closes at its edge); nil only with an empty view/video or a non-finite point.
    public func clampedFraction(of point: CGPoint) -> CGPoint? {
        guard let local = local(point) else { return nil }
        let clamped = page(CGPoint(x: min(max(local.x, 0), 1), y: min(max(local.y, 0), 1)))
        return CGPoint(x: min(max(clamped.x, 0), 1), y: min(max(clamped.y, 0), 1))
    }

    /// A view-point delta -> page-fraction delta (wheel); zero with an empty view/video.
    public func fractionDelta(_ delta: CGSize) -> CGSize {
        let rect = videoRect
        guard rect.width > 0, rect.height > 0, delta.width.isFinite, delta.height.isFinite else { return .zero }
        return CGSize(width: delta.width / (rect.width * zoom), height: delta.height / (rect.height * zoom))
    }

    /// Multiplies the zoom by `factor` (clamped to `zoomRange`), keeping the page point under `point` fixed (as far as
    /// the visible window can stay inside the page). Back at 1 the centre resets.
    public mutating func magnify(by factor: CGFloat, at point: CGPoint) {
        guard factor.isFinite, factor > 0, let local = local(point) else { return }
        let target = page(local)
        zoom = min(max(zoom * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        guard zoom > Self.zoomRange.lowerBound else {
            zoom = Self.zoomRange.lowerBound
            center = CGPoint(x: 0.5, y: 0.5)
            return
        }
        center = clampedCenter(CGPoint(x: target.x - (local.x - 0.5) / zoom, y: target.y - (local.y - 0.5) / zoom))
    }

    /// Moves a zoomed view by `delta` view points of finger travel (iOS two-finger pan, #444): the content follows the
    /// fingers; the visible window stays inside the page. Unzoomed, empty or non-finite: nothing.
    public mutating func pan(by delta: CGSize) {
        let rect = videoRect
        guard zoom > Self.zoomRange.lowerBound, rect.width > 0, rect.height > 0, delta.width.isFinite, delta.height.isFinite
        else { return }
        center = clampedCenter(CGPoint(x: center.x - delta.width / (rect.width * zoom), y: center.y - delta.height / (rect.height * zoom)))
    }

    /// The point as a fraction of the unzoomed video rect (may lie outside 0...1).
    private func local(_ point: CGPoint) -> CGPoint? {
        let rect = videoRect
        guard rect.width > 0, rect.height > 0, point.x.isFinite, point.y.isFinite else { return nil }
        return CGPoint(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
    }

    private func page(_ local: CGPoint) -> CGPoint {
        CGPoint(x: center.x + (local.x - 0.5) / zoom, y: center.y + (local.y - 0.5) / zoom)
    }

    private func clampedCenter(_ proposed: CGPoint) -> CGPoint {
        let half = 0.5 / zoom
        return CGPoint(x: min(max(proposed.x, half), 1 - half), y: min(max(proposed.y, half), 1 - half))
    }
}
