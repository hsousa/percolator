import CoreGraphics
import QuartzCore
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct BrowserVideoMappingTests {
    private func close(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 1e-9 && abs(a.y - b.y) < 1e-9 }

    @Test func letterboxesAndMapsPoints() throws {
        let m = BrowserVideoMapping(viewSize: CGSize(width: 1000, height: 1000), videoSize: CGSize(width: 1600, height: 900))
        #expect(m.videoRect == CGRect(x: 0, y: 218.75, width: 1000, height: 562.5))
        #expect(m.fraction(of: CGPoint(x: 500, y: 100)) == nil)  // top letterbox
        #expect(m.fraction(of: CGPoint(x: 500, y: 900)) == nil)  // bottom letterbox
        let mid = try #require(m.fraction(of: CGPoint(x: 500, y: 500)))
        #expect(close(mid, CGPoint(x: 0.5, y: 0.5)))
        let corner = try #require(m.fraction(of: CGPoint(x: 0, y: 218.75)))
        #expect(corner == .zero)
        let far = try #require(m.fraction(of: CGPoint(x: 1000, y: 781.25)))
        #expect(far == CGPoint(x: 1, y: 1))
    }

    @Test func pillarboxesATallVideo() {
        let m = BrowserVideoMapping(viewSize: CGSize(width: 1000, height: 500), videoSize: CGSize(width: 500, height: 500))
        #expect(m.videoRect == CGRect(x: 250, y: 0, width: 500, height: 500))
        #expect(m.fraction(of: CGPoint(x: 100, y: 250)) == nil)
        #expect(m.fraction(of: CGPoint(x: 900, y: 250)) == nil)
    }

    @Test func emptyVideoMapsNothing() {
        let m = BrowserVideoMapping(viewSize: CGSize(width: 100, height: 100), videoSize: .zero)
        #expect(m.fraction(of: CGPoint(x: 50, y: 50)) == nil)
        #expect(m.clampedFraction(of: CGPoint(x: 50, y: 50)) == nil)
        #expect(m.videoRect == .zero)
        #expect(m.displayRect == .zero)
        #expect(m.fractionDelta(CGSize(width: 10, height: 10)) == .zero)
    }

    @Test func zeroSizeViewMapsNothing() {
        var m = BrowserVideoMapping(viewSize: .zero, videoSize: CGSize(width: 1600, height: 900))
        #expect(m.videoRect == .zero)
        #expect(m.fraction(of: .zero) == nil)
        m.magnify(by: 2, at: .zero)
        #expect(m.zoom == 1)
        m.viewSize = CGSize(width: 0, height: 450)
        #expect(m.fraction(of: CGPoint(x: 0, y: 10)) == nil)
    }

    @Test func nonFiniteInputsMapNothing() {
        var m = BrowserVideoMapping(viewSize: CGSize(width: 800, height: 450), videoSize: CGSize(width: 1600, height: 900))
        #expect(m.fraction(of: CGPoint(x: CGFloat.nan, y: 10)) == nil)
        #expect(m.clampedFraction(of: CGPoint(x: 10, y: CGFloat.infinity)) == nil)
        #expect(m.fractionDelta(CGSize(width: CGFloat.nan, height: 1)) == .zero)
        m.magnify(by: .nan, at: CGPoint(x: 10, y: 10))
        m.magnify(by: -2, at: CGPoint(x: 10, y: 10))
        m.magnify(by: 0, at: CGPoint(x: 10, y: 10))
        #expect(m.zoom == 1 && m.center == CGPoint(x: 0.5, y: 0.5))
        let infinite = BrowserVideoMapping(viewSize: CGSize(width: 800, height: 450), videoSize: CGSize(width: CGFloat.infinity, height: 900))
        #expect(infinite.videoRect == .zero)
    }

    @Test func clampedFractionPinsTheLetterboxToTheEdge() throws {
        let m = BrowserVideoMapping(viewSize: CGSize(width: 1000, height: 1000), videoSize: CGSize(width: 1600, height: 900))
        let above = try #require(m.clampedFraction(of: CGPoint(x: 250, y: 0)))
        #expect(close(above, CGPoint(x: 0.25, y: 0)))
        let outside = try #require(m.clampedFraction(of: CGPoint(x: -500, y: 5000)))
        #expect(outside == CGPoint(x: 0, y: 1))
        let inside = try #require(m.clampedFraction(of: CGPoint(x: 500, y: 500)))
        #expect(close(inside, try #require(m.fraction(of: CGPoint(x: 500, y: 500)))))
    }

    @Test func zoomKeepsThePointUnderTheCursor() throws {
        var m = BrowserVideoMapping(viewSize: CGSize(width: 800, height: 450), videoSize: CGSize(width: 1600, height: 900))
        let before = try #require(m.fraction(of: CGPoint(x: 200, y: 100)))
        m.magnify(by: 2, at: CGPoint(x: 200, y: 100))
        let after = try #require(m.fraction(of: CGPoint(x: 200, y: 100)))
        #expect(close(before, after))
        #expect(m.zoom == 2)
        m.magnify(by: 100, at: .zero)
        #expect(m.zoom == 4)
        m.magnify(by: 0.0001, at: .zero)
        #expect(m.zoom == 1 && m.center == CGPoint(x: 0.5, y: 0.5))
    }

    @Test func zoomNearAnEdgeKeepsTheWindowInsideThePage() throws {
        var m = BrowserVideoMapping(viewSize: CGSize(width: 800, height: 450), videoSize: CGSize(width: 1600, height: 900))
        m.magnify(by: 4, at: .zero)
        #expect(m.center == CGPoint(x: 0.125, y: 0.125))
        // The top-left view corner shows the page's top-left corner, the far corner a quarter of it.
        #expect(try #require(m.fraction(of: .zero)) == .zero)
        #expect(close(try #require(m.fraction(of: CGPoint(x: 800, y: 450))), CGPoint(x: 0.25, y: 0.25)))
        // Fractions never leave 0...1 at any zoom.
        for x in stride(from: 0.0, through: 800, by: 100) {
            let f = try #require(m.fraction(of: CGPoint(x: x, y: 225)))
            #expect((0...1).contains(f.x) && (0...1).contains(f.y))
        }
    }

    @Test func zoomedFractionsMatchTheDrawnRect() throws {
        var m = BrowserVideoMapping(viewSize: CGSize(width: 800, height: 450), videoSize: CGSize(width: 1600, height: 900))
        m.magnify(by: 2, at: CGPoint(x: 600, y: 300))
        let display = m.displayRect
        #expect(display.width == 1600 && display.height == 900)
        // A page fraction drawn at a view point maps back to that fraction.
        let point = CGPoint(x: 333, y: 222)
        let f = try #require(m.fraction(of: point))
        let drawn = CGPoint(x: display.minX + f.x * display.width, y: display.minY + f.y * display.height)
        #expect(close(drawn, point))
    }

    @Test func deltasScaleWithZoom() {
        var m = BrowserVideoMapping(viewSize: CGSize(width: 800, height: 450), videoSize: CGSize(width: 1600, height: 900))
        #expect(m.fractionDelta(CGSize(width: 80, height: 45)) == CGSize(width: 0.1, height: 0.1))
        m.magnify(by: 2, at: CGPoint(x: 400, y: 225))
        #expect(m.fractionDelta(CGSize(width: 80, height: 45)) == CGSize(width: 0.05, height: 0.05))
    }

    @Test func rapidResizesKeepZoomAndCentre() throws {
        var m = BrowserVideoMapping(viewSize: CGSize(width: 800, height: 450), videoSize: CGSize(width: 1600, height: 900))
        m.magnify(by: 2, at: CGPoint(x: 200, y: 100))
        let center = m.center
        for width in [10.0, 1, 4000, 0, 799, 800] {
            m.viewSize = CGSize(width: width, height: 450)
            #expect(m.zoom == 2 && m.center == center)
            if width > 0 {
                let mid = try #require(m.fraction(of: CGPoint(x: width / 2, y: 225)))
                #expect(close(mid, center))
            }
        }
    }

    @MainActor @Test func theLayerViewPlacesTheClipAndContent() {
        let content = CALayer()
        let view = BrowserVideoLayerView(content: content)
        view.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        var m = BrowserVideoMapping(viewSize: CGSize(width: 1000, height: 1000), videoSize: CGSize(width: 1600, height: 900))
        view.mapping = m
        view.layout()
        #expect(content.superlayer?.frame == CGRect(x: 0, y: 218.75, width: 1000, height: 562.5))
        #expect(content.frame == CGRect(x: 0, y: 0, width: 1000, height: 562.5))
        m.magnify(by: 2, at: CGPoint(x: 500, y: 500))
        view.mapping = m
        view.layout()
        #expect(content.frame == CGRect(x: -500, y: -281.25, width: 2000, height: 1125))
        // An owner's stale view size never wins over the view's bounds.
        m.viewSize = CGSize(width: 1, height: 1)
        view.mapping = m
        view.layout()
        #expect(content.superlayer?.frame == CGRect(x: 0, y: 218.75, width: 1000, height: 562.5))
    }

    /// Two windows' views of one tab share the decoder's display layer: the last to join a window shows it; when it
    /// leaves its window the other (still in one) takes it back, so the surviving window is never blank.
    @MainActor @Test func theSharedLayerGoesBackToTheViewStillInAWindow() {
        let content = CALayer()
        let first = BrowserVideoLayerView(content: content)
        first.windowChanged(inWindow: true)
        let second = BrowserVideoLayerView(content: content)
        second.windowChanged(inWindow: true)
        #expect(second.showsContent && !first.showsContent)
        second.windowChanged(inWindow: false)
        #expect(first.showsContent && !second.showsContent)
        // A view out of every window never takes it.
        first.windowChanged(inWindow: false)
        #expect(content.superlayer == nil && !second.showsContent)
    }
}

/// Two fingers move a zoomed page view (#444, iOS): the content follows them, and the visible window stays inside the page.
@Suite(.timeLimit(.minutes(1))) struct BrowserVideoMappingPanTests {
    private func zoomed() -> BrowserVideoMapping {
        var m = BrowserVideoMapping(viewSize: CGSize(width: 1000, height: 1000), videoSize: CGSize(width: 1000, height: 1000))
        m.magnify(by: 2, at: CGPoint(x: 500, y: 500))
        return m
    }

    @Test func panningMovesTheContentWithTheFingers() {
        var m = zoomed()
        #expect(m.zoom == 2 && m.center == CGPoint(x: 0.5, y: 0.5))
        m.pan(by: CGSize(width: -100, height: 50))  // fingers left/down: the view moves right/up over the page
        #expect(abs(m.center.x - 0.55) < 1e-9 && abs(m.center.y - 0.475) < 1e-9)
    }

    @Test func panningStopsAtThePageEdges() {
        var m = zoomed()
        m.pan(by: CGSize(width: 10_000, height: -10_000))
        #expect(m.center == CGPoint(x: 0.25, y: 0.75))
    }

    /// Unzoomed, empty or non-finite: nothing moves.
    @Test func panningNeedsAZoomedPicture() {
        var m = BrowserVideoMapping(viewSize: CGSize(width: 1000, height: 1000), videoSize: CGSize(width: 1000, height: 1000))
        m.pan(by: CGSize(width: 100, height: 100))
        #expect(m.center == CGPoint(x: 0.5, y: 0.5))
        var z = zoomed()
        z.pan(by: CGSize(width: CGFloat.nan, height: 0))
        #expect(z.center == CGPoint(x: 0.5, y: 0.5))
        var empty = BrowserVideoMapping(viewSize: .zero, videoSize: .zero)
        empty.zoom = 2
        empty.pan(by: CGSize(width: 100, height: 0))
        #expect(empty.center == CGPoint(x: 0.5, y: 0.5))
    }
}
