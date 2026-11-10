import CoreGraphics
import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorUI

@Suite("SimulatorHitMap", .timeLimit(.minutes(1)))
struct SimulatorHitMapTests {
    private static let area = CGSize(width: 600, height: 500)

    private static func group(degrees: Int, frames: [SimulatorFrame] = [SimulatorFrameLayoutTests.phone],
                              pixels: CGSize = SimulatorFrameLayoutTests.phonePixels) -> SimulatorDeviceGroup {
        let upright = SimulatorFrameLayoutTests.make(frames: frames, pixels: pixels, degrees: 0,
                                                     available: SimulatorDeviceGroup.uprightArea(area))
        return SimulatorDeviceGroup(upright: upright, degrees: degrees, available: area)
    }

    private static func near(_ a: CGPoint?, _ b: CGPoint?, _ tolerance: CGFloat = 1e-6) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return abs(a.x - b.x) < tolerance && abs(a.y - b.y) < tolerance
    }

    /// Unzoomed and flat, the map agrees with the picture mapping on the final screen rect (displayed orientation).
    @Test(arguments: [0, 90, 180, 270])
    func flatAndUnzoomedItIsThePictureMapping(_ degrees: Int) {
        let group = Self.group(degrees: degrees)
        let map = SimulatorHitMap(group: group, zoom: .fit, area: Self.area, fold: nil)
        let screen = group.displayed(group.upright.screen)
        #expect(map.screenRect == screen)
        for fraction in [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.9, y: 0.75), CGPoint(x: 0, y: 1)] {
            let point = CGPoint(x: screen.minX + screen.width * fraction.x, y: screen.minY + screen.height * fraction.y)
            let expected = SimulatorInputMapping.normalized(
                CGPoint(x: point.x - screen.minX, y: point.y - screen.minY), viewSize: screen.size,
                pixelSize: SimulatorFrameLayoutTests.phonePixels, orientationDegrees: degrees)
            #expect(Self.near(map.devicePoint(point, clamping: false), expected, 1e-4), "\(fraction) at \(degrees)")
        }
    }

    @Test func offTheScreenIsNothingUnlessADragClampsIt() {
        let map = SimulatorHitMap(group: Self.group(degrees: 0), zoom: .fit, area: Self.area, fold: nil)
        let screen = map.screenRect
        let outside = CGPoint(x: screen.minX - 30, y: screen.midY)
        #expect(map.devicePoint(outside, clamping: false) == nil)
        #expect(Self.near(map.devicePoint(outside, clamping: true), CGPoint(x: 0, y: 0.5), 1e-4))
        #expect(map.devicePoint(CGPoint(x: CGFloat.nan, y: 0), clamping: true) == nil)
    }

    /// Zoomed, a pane point maps as the point it covers at fit.
    @Test func zoomMapsThroughTheInverseZoom() {
        let group = Self.group(degrees: 90)
        let flat = SimulatorHitMap(group: group, zoom: .fit, area: Self.area, fold: nil)
        let content = group.displayed(group.upright.body)
        let zoom = SimulatorZoom.fit.zoomed(to: 3, anchor: CGPoint(x: 250, y: 200), content: content, area: Self.area)
        let map = SimulatorHitMap(group: group, zoom: zoom, area: Self.area, fold: nil)
        #expect(map.screenRect == zoom.apply(flat.screenRect, area: Self.area))
        for point in [CGPoint(x: 250, y: 200), CGPoint(x: 300, y: 260)] {
            let atFit = zoom.invert(point, area: Self.area)
            #expect(Self.near(map.devicePoint(point, clamping: false), flat.devicePoint(atFit, clamping: false)))
        }
    }

    /// The touch layer covers only the part of the zoomed screen inside the pane.
    @Test func theVisibleScreenIsClippedToThePane() {
        let group = Self.group(degrees: 0)
        let content = group.displayed(group.upright.body)
        let zoom = SimulatorZoom.fit.zoomed(to: 6, anchor: CGPoint(x: 300, y: 250), content: content, area: Self.area)
        let map = SimulatorHitMap(group: group, zoom: zoom, area: Self.area, fold: nil)
        #expect(map.visibleScreenRect == CGRect(origin: .zero, size: Self.area))
        let unzoomed = SimulatorHitMap(group: group, zoom: .fit, area: Self.area, fold: nil)
        #expect(unzoomed.visibleScreenRect == unzoomed.screenRect)
    }

    /// Both halves bent (each its share, `SimulatorFold.bends`): a point drawn on either maps to the flat point it
    /// shows; just past a half's drawn far edge (nearer the viewer: drawn past the flat screen's) is nothing.
    @Test(arguments: [true, false])
    func bothBentHalvesMapThroughTheirProjections(_ movesFirst: Bool) throws {
        let duo = SimulatorFrameLayoutTests.cover // portrait opening: a horizontal hinge
        let group = Self.group(degrees: 0, frames: [duo], pixels: SimulatorFrameLayoutTests.coverPixels)
        var geometry = try #require(SimulatorFold.Geometry(group.upright, degrees: 0))
        geometry.movesFirst = movesFirst
        let bend = 30.0
        let map = SimulatorHitMap(group: group, zoom: .fit, area: Self.area, fold: .init(geometry: geometry, bend: bend))
        let bends = SimulatorFold.bends(bend)
        let screen = group.upright.screen
        // The top half at 30 % across, 20 % down; the bottom one at 30 % across, 80 % down.
        for (fraction, top) in [(CGPoint(x: 0.3, y: 0.2), true), (CGPoint(x: 0.3, y: 0.8), false)] {
            let half: SimulatorFold.Half = top == movesFirst ? .moving : .stationary
            let transform = SimulatorFold.transform(geometry, bend: half == .moving ? bends.moving : bends.stationary, half: half)
            let flatPoint = CGPoint(x: screen.minX + screen.width * fraction.x, y: screen.minY + screen.height * fraction.y)
            let drawn = try #require(SimulatorFold.project(flatPoint, transform))
            #expect(Self.near(map.devicePoint(group.displayed(CGRect(origin: drawn, size: .zero)).origin, clamping: false),
                              fraction, 1e-4), "\(fraction)")
        }
        for (edge, top) in [(CGPoint(x: screen.midX, y: screen.minY), true), (CGPoint(x: screen.midX, y: screen.maxY), false)] {
            let half: SimulatorFold.Half = top == movesFirst ? .moving : .stationary
            let transform = SimulatorFold.transform(geometry, bend: half == .moving ? bends.moving : bends.stationary, half: half)
            let drawn = try #require(SimulatorFold.project(edge, transform))
            let past = CGPoint(x: drawn.x, y: drawn.y + (top ? -1 : 1))
            #expect(map.devicePoint(group.displayed(CGRect(origin: past, size: .zero)).origin, clamping: false) == nil)
            #expect(Self.near(map.devicePoint(group.displayed(CGRect(origin: drawn, size: .zero)).origin, clamping: false),
                              CGPoint(x: 0.5, y: top ? 0 : 1), 1e-4))
        }
    }
}
