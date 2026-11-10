#if os(macOS)
import Foundation
import QuartzCore
import Testing

@testable import PercolatorUI

@MainActor @Suite("SimulatorPictureMirror", .timeLimit(.minutes(1)))
struct SimulatorPictureMirrorTests {
    private final class Box {}

    @Test func everyAttachedLayerShowsWhatIsShown() {
        let mirror = SimulatorPictureMirror()
        let first = CALayer(), second = CALayer()
        mirror.attach(first)
        mirror.attach(second)
        let picture = Box()
        mirror.show(picture)
        #expect(first.contents as AnyObject === picture)
        #expect(second.contents as AnyObject === picture)
    }

    @Test func aLayerAttachedLaterStartsWithTheCurrentPicture() {
        let mirror = SimulatorPictureMirror()
        let picture = Box()
        mirror.show(picture)
        let late = CALayer()
        mirror.attach(late)
        #expect(late.contents as AnyObject === picture)
    }

    @Test func aDetachedLayerKeepsItsLastPictureAndGetsNoMore() {
        let mirror = SimulatorPictureMirror()
        let layer = CALayer()
        mirror.attach(layer)
        let first = Box(), second = Box()
        mirror.show(first)
        mirror.detach(layer)
        mirror.show(second)
        #expect(layer.contents as AnyObject === first)
        #expect(mirror.attachedCount == 0)
    }

    @Test func aDroppedLayerIsNotKeptAlive() async {
        let mirror = SimulatorPictureMirror()
        weak var dropped: CALayer?
        // Core Animation's transaction may hold the layer until the run loop turns: drain, then wait for it to go.
        autoreleasepool {
            let layer = CALayer()
            dropped = layer
            mirror.attach(layer)
        }
        CATransaction.flush()
        #expect(await waitUntil { dropped == nil }, "the mirror holds its layers weakly")
        mirror.show(Box())
        #expect(mirror.attachedCount == 0)
    }

    /// The ring renderer shows each frame on its mirror too: the bent panel's layer shows the same surface.
    @Test func theRingRendererFeedsItsMirror() async throws {
        let ring = try TestRing(width: 4, height: 4)
        defer { ring.close() }
        let layer = CALayer(), panel = CALayer()
        let mirror = SimulatorPictureMirror()
        mirror.attach(panel)
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        renderer.mirror = mirror
        defer { renderer.stop() }
        renderer.start()
        ring.publish(byte: 0x22)
        #expect(await waitUntil { layer.contents != nil && panel.contents as AnyObject === layer.contents as AnyObject })
    }
}
#endif
