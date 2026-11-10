import CoreGraphics
import Foundation
import Testing

@testable import PercolatorUI

@Suite("SimulatorZoom", .timeLimit(.minutes(1)))
struct SimulatorZoomTests {
    private static let area = CGSize(width: 400, height: 600)
    /// The device body at fit, centred in `area`.
    private static let content = CGRect(x: 100, y: 50, width: 200, height: 500)

    private static func near(_ a: CGPoint, _ b: CGPoint, _ tolerance: CGFloat = 1e-6) -> Bool {
        abs(a.x - b.x) < tolerance && abs(a.y - b.y) < tolerance
    }

    @Test func fitDrawsTheDeviceUnchanged() {
        let zoom = SimulatorZoom.fit
        #expect(zoom.isFit)
        #expect(!zoom.pans)
        #expect(zoom.apply(Self.content, area: Self.area) == Self.content)
        #expect(zoom.invert(CGPoint(x: 12, y: 34), area: Self.area) == CGPoint(x: 12, y: 34))
    }

    @Test func zoomingKeepsTheAnchoredPointUnderThePointer() {
        let anchor = CGPoint(x: 180, y: 200)
        let fitPoint = SimulatorZoom.fit.invert(anchor, area: Self.area)
        let zoom = SimulatorZoom.fit.zoomed(to: 3, anchor: anchor, content: Self.content, area: Self.area)
        #expect(zoom.scale == 3)
        #expect(zoom.pans)
        #expect(Self.near(zoom.apply(fitPoint, area: Self.area), anchor))
        // Twice more, anchored elsewhere: the point under the new anchor stays too.
        let second = CGPoint(x: 250, y: 400)
        let under = zoom.invert(second, area: Self.area)
        let more = zoom.zoomed(to: 4, anchor: second, content: Self.content, area: Self.area)
        #expect(Self.near(more.apply(under, area: Self.area), second))
    }

    @Test func applyAndInvertAreInverses() {
        let zoom = SimulatorZoom.fit.zoomed(to: 2.5, anchor: CGPoint(x: 130, y: 90), content: Self.content, area: Self.area)
        for point in [CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 300), CGPoint(x: 333, y: 17)] {
            #expect(Self.near(zoom.invert(zoom.apply(point, area: Self.area), area: Self.area), point))
        }
    }

    @Test func buttonsStepThroughTheZoomLevelsAboutTheCentre() {
        var zoom = SimulatorZoom.fit
        var seen: [CGFloat] = []
        for _ in 0..<8 {
            zoom = zoom.zoomedIn(content: Self.content, area: Self.area)
            seen.append(zoom.scale)
        }
        #expect(seen == [1.5, 2, 3, 4, 6, 8, 8, 8])
        // The centre stays put (the device is centred: no pan clamps it).
        let centre = CGPoint(x: Self.area.width / 2, y: Self.area.height / 2)
        #expect(Self.near(zoom.apply(centre, area: Self.area), centre))
        seen = []
        for _ in 0..<8 {
            zoom = zoom.zoomedOut(content: Self.content, area: Self.area)
            seen.append(zoom.scale)
        }
        #expect(seen == [6, 4, 3, 2, 1.5, 1, 1, 1])
        #expect(zoom.isFit, "back at fit, the pan is gone too")
    }

    @Test func zoomingOutToFitDropsThePan() {
        let zoomed = SimulatorZoom.fit.zoomed(to: 1.5, anchor: CGPoint(x: 10, y: 10), content: Self.content, area: Self.area)
        #expect(zoomed.offset != .zero)
        #expect(zoomed.zoomedOut(content: Self.content, area: Self.area) == .fit)
    }

    @Test func belowFitTheButtonsGoBackToFit() {
        let small = SimulatorZoom.fit.zoomed(to: 0.5, anchor: .zero, content: Self.content, area: Self.area)
        #expect(small.scale == 0.5)
        #expect(!small.pans)
        #expect(small.zoomedOut(content: Self.content, area: Self.area).scale == 0.5, "nothing smaller than a step down")
        #expect(small.zoomedIn(content: Self.content, area: Self.area) == .fit)
    }

    @Test func scaleIsClampedToItsRange() {
        let anchor = CGPoint(x: 200, y: 300)
        #expect(SimulatorZoom.fit.zoomed(to: 100, anchor: anchor, content: Self.content, area: Self.area).scale == SimulatorZoom.maxScale)
        #expect(SimulatorZoom.fit.zoomed(to: 0.01, anchor: anchor, content: Self.content, area: Self.area).scale == SimulatorZoom.minScale)
    }

    @Test func panningStopsAtTheDevicesEdges() {
        let zoom = SimulatorZoom.fit.zoomed(to: 4, anchor: CGPoint(x: 200, y: 300), content: Self.content, area: Self.area)
        // Far right: the device's left edge can't come past the pane's left edge.
        let right = zoom.panned(by: CGSize(width: 10_000, height: 0), content: Self.content, area: Self.area)
        #expect(abs(right.apply(Self.content, area: Self.area).minX) < 1e-6)
        let left = zoom.panned(by: CGSize(width: -10_000, height: 0), content: Self.content, area: Self.area)
        #expect(abs(left.apply(Self.content, area: Self.area).maxX - Self.area.width) < 1e-6)
        let down = zoom.panned(by: CGSize(width: 0, height: 10_000), content: Self.content, area: Self.area)
        #expect(abs(down.apply(Self.content, area: Self.area).minY) < 1e-6)
        let up = zoom.panned(by: CGSize(width: 0, height: -10_000), content: Self.content, area: Self.area)
        #expect(abs(up.apply(Self.content, area: Self.area).maxY - Self.area.height) < 1e-6)
        // A small pan moves by exactly that much.
        let nudged = zoom.panned(by: CGSize(width: 5, height: -7), content: Self.content, area: Self.area)
        #expect(Self.near(CGPoint(x: nudged.offset.width, y: nudged.offset.height),
                          CGPoint(x: zoom.offset.width + 5, y: zoom.offset.height - 7)))
    }

    /// The device narrower than the pane at this zoom (but taller): it stays centred across, pans only up and down.
    @Test func aSideThatFitsStaysCentred() {
        let zoom = SimulatorZoom.fit.zoomed(to: 1.5, anchor: CGPoint(x: 0, y: 0), content: Self.content, area: Self.area)
        let drawn = zoom.apply(Self.content, area: Self.area)
        #expect(drawn.width < Self.area.width)
        #expect(abs(drawn.midX - Self.area.width / 2) < 1e-6)
        #expect(drawn.minY <= 0 && drawn.maxY >= Self.area.height)
        let panned = zoom.panned(by: CGSize(width: 50, height: 0), content: Self.content, area: Self.area)
        #expect(panned == zoom)
    }

    @Test func hostileInputsNeverTrapOrMove() {
        let zoom = SimulatorZoom.fit.zoomed(to: 2, anchor: CGPoint(x: 200, y: 300), content: Self.content, area: Self.area)
        #expect(zoom.zoomed(to: .nan, anchor: .zero, content: Self.content, area: Self.area) == zoom)
        #expect(zoom.zoomed(to: 3, anchor: CGPoint(x: CGFloat.infinity, y: 0), content: Self.content, area: Self.area) == zoom)
        #expect(zoom.panned(by: CGSize(width: CGFloat.nan, height: 1), content: Self.content, area: Self.area) == zoom)
        #expect(zoom.zoomed(by: 0, anchor: .zero, content: Self.content, area: Self.area) == zoom)
        #expect(zoom.zoomed(by: -2, anchor: .zero, content: Self.content, area: Self.area) == zoom)
        // A degenerate area or content: fit.
        #expect(zoom.clamped(content: Self.content, area: .zero) == .fit)
        #expect(zoom.clamped(content: .zero, area: Self.area) == .fit)
    }

    @Test func pinchingMultipliesTheScale() {
        let zoom = SimulatorZoom.fit.zoomed(by: 1.25, anchor: CGPoint(x: 200, y: 300), content: Self.content, area: Self.area)
        #expect(abs(zoom.scale - 1.25) < 1e-9)
        #expect(abs(zoom.zoomed(by: 2, anchor: CGPoint(x: 200, y: 300), content: Self.content, area: Self.area).scale - 2.5) < 1e-9)
    }

    /// Actual size: one device pixel on one screen pixel. A screen drawn 300 pt wide for 1200 px at fit on a 2x display
    /// = 0.25 pt per device pixel, so one device pixel (0.5 pt) is scale 2.
    @Test func actualSizeMapsOneDevicePixelToOneScreenPixel() {
        #expect(SimulatorZoom.actualSizeScale(screenAtFit: CGSize(width: 300, height: 600),
                                              pixels: CGSize(width: 1200, height: 2400), displayScale: 2) == 2)
        #expect(SimulatorZoom.actualSizeScale(screenAtFit: CGSize(width: 300, height: 600),
                                              pixels: CGSize(width: 1200, height: 2400), displayScale: 1) == 4)
        for (fit, pixels, display) in [(CGSize.zero, CGSize(width: 1, height: 1), CGFloat(2)),
                                       (CGSize(width: 1, height: 1), CGSize.zero, 2),
                                       (CGSize(width: 1, height: 1), CGSize(width: 1, height: 1), 0),
                                       (CGSize(width: CGFloat.nan, height: 1), CGSize(width: 1, height: 1), 2)] {
            #expect(SimulatorZoom.actualSizeScale(screenAtFit: fit, pixels: pixels, displayScale: display) == nil)
        }
    }

    @Test func actualSizeZoomsAboutTheCentre() {
        let zoom = SimulatorZoom.fit.actualSize(scale: 3, content: Self.content, area: Self.area)
        #expect(zoom.scale == 3)
        let centre = CGPoint(x: 200, y: 300)
        #expect(Self.near(zoom.apply(centre, area: Self.area), centre))
        #expect(SimulatorZoom.fit.actualSize(scale: nil, content: Self.content, area: Self.area) == .fit)
    }

    /// The area's drag and pinch leave a gesture that STARTS over the screen to the touch layer (a drag there is the
    /// device's: panning too would move the picture under the finger); one under way keeps going wherever it is.
    @Test func theAreasGesturesLeaveTheScreenToTheDevice() {
        let screen = CGRect(x: 100, y: 100, width: 200, height: 300)
        #expect(!SimulatorZoom.areaGestureApplies(start: CGPoint(x: 150, y: 200), screen: screen, ongoing: false))
        #expect(SimulatorZoom.areaGestureApplies(start: CGPoint(x: 50, y: 200), screen: screen, ongoing: false))
        #expect(SimulatorZoom.areaGestureApplies(start: CGPoint(x: 150, y: 200), screen: screen, ongoing: true))
    }
}
