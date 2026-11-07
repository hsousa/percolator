#if os(macOS)
import CoreVideo
import Foundation
import IOSurface
import QuartzCore
import Synchronization
import Testing
@testable import PercolatorUI

private final class Counter: Sendable {
    private let value = Atomic<Int>(0)
    var count: Int { value.load(ordering: .acquiring) }
    func bump() { value.add(1, ordering: .acquiringAndReleasing) }
}

private final class LastValue: Sendable {
    private let value = Mutex<Int?>(nil)
    var current: Int? { value.withLock { $0 } }
    func set(_ new: Int) { value.withLock { $0 = new } }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct RingRendererTests {
    private func surface(_ layer: CALayer) -> IOSurface? { layer.contents.flatMap { $0 as? IOSurface } }

    private func identity(_ layer: CALayer) -> ObjectIdentifier? { surface(layer).map(ObjectIdentifier.init) }

    private func firstByte(_ surface: IOSurface) -> UInt8 {
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        return surface.baseAddress.load(as: UInt8.self)
    }

    private func shows(_ layer: CALayer, byte: UInt8) -> Bool { surface(layer).map { firstByte($0) == byte } ?? false }

    @Test func aPublishedFrameBecomesAnIOSurfaceOfTheRingsSize() async throws {
        let ring = try TestRing(width: 6, height: 3)
        defer { ring.close() }
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        defer { renderer.stop() }
        renderer.start()
        ring.publish(byte: 0x11)
        #expect(await waitUntil { shows(layer, byte: 0x11) })
        let shown = try #require(surface(layer))
        #expect(shown.width == 6)
        #expect(shown.height == 3)
        #expect(shown.pixelFormat == kCVPixelFormatType_32BGRA)
    }

    /// A ring row of 1206 px = 4824 bytes is not 16-aligned: Metal refuses an IOSurface texture with such rows, so Core
    /// Animation drew nothing (blank picture). The surface must carry an aligned stride; the rows are still copied whole.
    @Test func theSurfaceHasAGpuAlignedStrideWhateverTheRingsRowWidth() async throws {
        let ring = try TestRing(width: 1206, height: 5)
        defer { ring.close() }
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        defer { renderer.stop() }
        renderer.start()
        ring.publish(byte: 0x5A)
        #expect(await waitUntil { shows(layer, byte: 0x5A) })
        let shown = try #require(surface(layer))
        #expect(shown.bytesPerRow % 16 == 0, "bytesPerRow \(shown.bytesPerRow)")
        #expect(shown.bytesPerRow >= 1206 * 4)
        shown.lock(options: .readOnly, seed: nil)
        defer { shown.unlock(options: .readOnly, seed: nil) }
        let lastPixel = (shown.height - 1) * shown.bytesPerRow + (shown.width - 1) * 4
        #expect(shown.baseAddress.load(fromByteOffset: lastPixel, as: UInt8.self) == 0x5A)
    }

    @Test func anUnchangedCounterKeepsTheContentsAndANewFrameReplacesThem() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        defer { renderer.stop() }
        renderer.start()
        ring.publish(byte: 1)
        #expect(await waitUntil { shows(layer, byte: 1) })
        let first = try #require(identity(layer))
        try await Task.sleep(for: .milliseconds(200))
        #expect(identity(layer) == first, "no new frame: contents object untouched")
        ring.publish(byte: 2)
        #expect(await waitUntil { shows(layer, byte: 2) })
        #expect(identity(layer) != first)
    }

    @Test func surfacesAreReused() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        defer { renderer.stop() }
        renderer.start()
        var seen = Set<ObjectIdentifier>()
        for byte in UInt8(1)...6 {
            ring.publish(byte: byte)
            #expect(await waitUntil { shows(layer, byte: byte) })
            if let id = identity(layer) { seen.insert(id) }
        }
        #expect(seen.count <= 2)
        #expect(seen.count == 2, "double buffered")
    }

    @Test func anEpochChangeReportsTheRingReplacedOnce() async throws {
        let ring = try TestRing(epoch: 3)
        defer { ring.close() }
        let layer = CALayer()
        let replaced = Counter()
        let renderer = RingRenderer(ringName: ring.name, layer: layer, onRingReplaced: { replaced.bump() })
        defer { renderer.stop() }
        renderer.start()
        ring.publish(byte: 4)
        #expect(await waitUntil { shows(layer, byte: 4) })
        ring.retire(successorEpoch: 4)
        #expect(await waitUntil { replaced.count == 1 })
        ring.heartbeat()
        ring.publish(byte: 5)
        try await Task.sleep(for: .milliseconds(200))
        #expect(replaced.count == 1, "once per new epoch")
        // The owner rebinds to the successor ring; the renderer follows it.
        let successor = try TestRing(width: 8, height: 4, epoch: 4)
        defer { successor.close() }
        renderer.rebind(ringName: successor.name)
        successor.publish(byte: 9)
        #expect(await waitUntil { shows(layer, byte: 9) && surface(layer)?.width == 8 })
        #expect(replaced.count == 1)
    }

    @Test func anUnlinkedRingKeepsTheLastFrame() async throws {
        let ring = try TestRing()
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        defer { renderer.stop() }
        renderer.start()
        ring.publish(byte: 7)
        #expect(await waitUntil { shows(layer, byte: 7) })
        let shown = identity(layer)
        ring.close()
        try await Task.sleep(for: .milliseconds(200))
        #expect(identity(layer) == shown)
        #expect(shows(layer, byte: 7))
    }

    @Test func aMissingRingIsRetriedUntilItAppears() async throws {
        let name = TestRing.makeName()
        let layer = CALayer()
        let renderer = RingRenderer(ringName: name, layer: layer, retryInterval: .milliseconds(100))
        defer { renderer.stop() }
        renderer.start()
        try await Task.sleep(for: .milliseconds(150))
        #expect(layer.contents == nil)
        let ring = try TestRing(name: name)
        defer { ring.close() }
        ring.publish(byte: 3)
        #expect(await waitUntil { shows(layer, byte: 3) })
    }

    @Test func stopHaltsUpdatesAndIsIdempotent() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        renderer.start()
        ring.publish(byte: 1)
        #expect(await waitUntil { shows(layer, byte: 1) })
        let shown = identity(layer)
        renderer.stop()
        renderer.stop()
        ring.publish(byte: 2)
        try await Task.sleep(for: .milliseconds(200))
        #expect(identity(layer) == shown)
        #expect(shows(layer, byte: 1))
    }

    @Test func orientationIsExposedNotApplied() async throws {
        let ring = try TestRing(orientation: 90)
        defer { ring.close() }
        let layer = CALayer()
        let presented = LastValue()
        let renderer = RingRenderer(ringName: ring.name, layer: layer, onFrame: { presented.set($0) })
        defer { renderer.stop() }
        renderer.start()
        ring.publish(byte: 1)
        #expect(await waitUntil { presented.current == 90 })
        #expect(renderer.orientationDegrees == 90)
        #expect(surface(layer)?.width == 4, "frames are not rotated")
        ring.publish(byte: 2, orientation: 270)
        #expect(await waitUntil { presented.current == 270 })
    }

    @Test func aDroppedRendererDeinitsAndStops() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        weak var weakRenderer: RingRenderer?
        do {
            let renderer = RingRenderer(ringName: ring.name, layer: layer)
            weakRenderer = renderer
            renderer.start()
            ring.publish(byte: 1)
            #expect(await waitUntil { shows(layer, byte: 1) })
        }
        #expect(await waitUntil { weakRenderer == nil }, "no retain cycle through the timer or the layer")
        let shown = identity(layer)
        ring.publish(byte: 2)
        try await Task.sleep(for: .milliseconds(150))
        #expect(identity(layer) == shown)
    }

    // MARK: Replaced-ring guard and vanished rings

    @Test func aRebindBetweenTheDecisionAndTheCallbackSuppressesIt() async throws {
        let ring = try TestRing(epoch: 3)
        defer { ring.close() }
        let successor = try TestRing(epoch: 4)
        defer { successor.close() }
        let layer = CALayer()
        let replaced = Counter()
        let renderer = RingRenderer(ringName: ring.name, layer: layer, onRingReplaced: { replaced.bump() })
        defer { renderer.stop() }
        let decided = Counter()
        renderer.beforeCallbackDelivery = {
            // The owner rebinds right after the renderer decided, before the callback was delivered.
            if decided.count == 0 { renderer.rebind(ringName: successor.name) }
            decided.bump()
        }
        renderer.start()
        ring.publish(byte: 1)
        #expect(await waitUntil { shows(layer, byte: 1) })
        ring.retire(successorEpoch: 4)
        #expect(await waitUntil { decided.count >= 1 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(replaced.count == 0, "stale decision dropped")
    }

    @Test func aRingRecreatedUnderTheSameNameWithoutAnEpochStampIsReportedOnce() async throws {
        let name = TestRing.makeName()
        let old = try TestRing(name: name)
        defer { old.close() }
        let layer = CALayer()
        let replaced = Counter()
        let renderer = RingRenderer(ringName: name, layer: layer, staleReopenInterval: .milliseconds(250),
                                    onRingReplaced: { replaced.bump() })
        defer { renderer.stop() }
        renderer.start()
        old.publish(byte: 1)
        #expect(await waitUntil { shows(layer, byte: 1) })
        // The worker crashed: its name is gone (no epoch stamped) and a new one took it over.
        old.unlink()
        let successor = try TestRing(epoch: 1, name: name)
        defer { successor.close() }
        successor.publish(byte: 2)
        successor.publish(byte: 3)
        #expect(await waitUntil { replaced.count == 1 })
        try await Task.sleep(for: .milliseconds(800))
        #expect(replaced.count == 1, "once per identity")
        #expect(shows(layer, byte: 1), "last frame kept until the owner rebinds")
    }

    @Test func aVanishedRingThatIsNotRecreatedKeepsTheLastFrameWithoutACallback() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let replaced = Counter()
        let renderer = RingRenderer(ringName: ring.name, layer: layer, staleReopenInterval: .milliseconds(150),
                                    onRingReplaced: { replaced.bump() })
        defer { renderer.stop() }
        renderer.start()
        ring.publish(byte: 5)
        #expect(await waitUntil { shows(layer, byte: 5) })
        ring.unlink()
        try await Task.sleep(for: .milliseconds(700))
        #expect(replaced.count == 0)
        #expect(shows(layer, byte: 5))
    }

    @Test func anAdvancingCounterNeverProbesTheName() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let replaced = Counter()
        let renderer = RingRenderer(ringName: ring.name, layer: layer, staleReopenInterval: .milliseconds(150),
                                    onRingReplaced: { replaced.bump() })
        defer { renderer.stop() }
        renderer.start()
        // Heartbeats keep the counter moving; even with the name swapped for a different object nothing is reported
        // while the mapped ring is alive.
        let swap = try TestRing(name: TestRing.makeName())
        defer { swap.close() }
        let deadline = ContinuousClock.now + .milliseconds(700)
        while ContinuousClock.now < deadline {
            ring.heartbeat()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(replaced.count == 0)
    }

    // MARK: Lost rings (`onRingLost`)

    /// The worker's pump died without retiring its ring: the counter stops and the name still opens the same ring.
    /// `onRingLost` fires once the counter has been still for the interval, then at most once per interval.
    @Test func aRingThatStopsPublishingIsReportedLostOncePerInterval() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let lost = Instants()
        let interval = Duration.milliseconds(250)
        let renderer = RingRenderer(ringName: ring.name, layer: layer, staleReopenInterval: interval,
                                    onRingLost: { lost.record() })
        defer { renderer.stop() }
        renderer.start()
        let published = ContinuousClock.now
        ring.publish(byte: 1)
        #expect(await waitUntil { shows(layer, byte: 1) })
        #expect(await waitUntil { lost.count >= 2 })
        let times = lost.all
        #expect(times[0] - published >= interval, "not before the counter was still for the interval")
        #expect(times[1] - times[0] >= .milliseconds(200), "rate-limited to one per interval")
        #expect(shows(layer, byte: 1), "last frame kept")
    }

    @Test func aNameUnlinkedBeforeTheFirstOpenIsReportedLost() async throws {
        let ring = try TestRing()
        ring.unlink()
        defer { ring.close() }
        let lost = Instants()
        let renderer = RingRenderer(ringName: ring.name, layer: CALayer(), retryInterval: .milliseconds(50),
                                    staleReopenInterval: .milliseconds(250), onRingLost: { lost.record() })
        defer { renderer.stop() }
        renderer.start()
        #expect(await waitUntil { lost.count >= 1 })
    }

    @Test func anAdvancingCounterIsNeverReportedLost() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let lost = Instants()
        let interval = Duration.milliseconds(500)
        let renderer = RingRenderer(ringName: ring.name, layer: CALayer(), staleReopenInterval: interval,
                                    onRingLost: { lost.record() })
        defer { renderer.stop() }
        renderer.start()
        let deadline = ContinuousClock.now + .milliseconds(1500)
        var last = ContinuousClock.now
        var maxGap = Duration.zero
        while ContinuousClock.now < deadline {
            ring.heartbeat()
            let now = ContinuousClock.now
            maxGap = max(maxGap, now - last)
            last = now
            try await Task.sleep(for: .milliseconds(20))
        }
        let reported = lost.count
        maxGap = max(maxGap, ContinuousClock.now - last)
        // A loaded machine can stall this loop (the last sleep too) past the interval; then the counter really was still.
        #expect(reported == 0 || maxGap >= interval / 2, "max heartbeat gap \(maxGap)")
    }

    /// The owner rebinds from inside the callback (so it is never called under the renderer's lock: `rebind` takes it),
    /// and the rebind re-arms the rate limit: the new missing name is reported well before another interval passed.
    @Test func aRebindReArmsTheLostReportAndTheCallbackRunsOutsideTheLock() async throws {
        let first = TestRing.makeName()
        let second = TestRing.makeName()
        let interval = Duration.seconds(5)
        let lost = Instants()
        let holder = RendererHolder()
        let renderer = RingRenderer(ringName: first, layer: CALayer(), retryInterval: .milliseconds(50),
                                    staleReopenInterval: interval, onRingLost: {
                                        lost.record()
                                        if lost.count == 1 { holder.renderer?.rebind(ringName: second) }
                                    })
        holder.renderer = renderer
        defer { renderer.stop() }
        renderer.start()
        #expect(await waitUntil { lost.count >= 2 })
        let times = lost.all
        #expect(times[1] - times[0] < interval, "rebind re-armed the report")
        holder.renderer = nil
    }

    @Test func aRebindBetweenTheLostDecisionAndTheCallbackSuppressesIt() async throws {
        let successor = try TestRing()
        defer { successor.close() }
        let lost = Instants()
        let renderer = RingRenderer(ringName: TestRing.makeName(), layer: CALayer(), retryInterval: .milliseconds(30),
                                    staleReopenInterval: .seconds(5), onRingLost: { lost.record() })
        defer { renderer.stop() }
        let decided = Counter()
        renderer.beforeCallbackDelivery = {
            if decided.count == 0 { renderer.rebind(ringName: successor.name) }
            decided.bump()
        }
        renderer.start()
        #expect(await waitUntil { decided.count >= 1 })
        successor.publish(byte: 1)
        try await Task.sleep(for: .milliseconds(150))
        #expect(lost.count == 0, "stale decision dropped")
    }
}

private final class Instants: Sendable {
    private let value = Mutex<[ContinuousClock.Instant]>([])
    var all: [ContinuousClock.Instant] { value.withLock { $0 } }
    var count: Int { all.count }
    func record() { value.withLock { $0.append(.now) } }
}

private final class RendererHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var held: RingRenderer?
    var renderer: RingRenderer? {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }
}
#endif
