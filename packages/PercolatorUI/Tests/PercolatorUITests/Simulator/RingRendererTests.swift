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
        // In the ring before the first tick: one landing between a tick's counter read and its copy is copied again on the
        // next tick, into another surface (#755, #1688).
        ring.publish(byte: 1)
        renderer.start()
        #expect(await waitUntil { shows(layer, byte: 1) })
        let first = try #require(identity(layer))
        let ticks = renderer.stats.ticks
        #expect(await waitUntil { renderer.stats.ticks >= ticks + 5 })
        #expect(identity(layer) == first, "no new frame: contents object untouched")
        // Surfaces cycle, so the same one could be back by chance.
        #expect(renderer.stats.copies == 1)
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
        #expect(seen.count <= RingRenderer.surfaceCount)
        #expect(seen.count == RingRenderer.surfaceCount, "all reused surfaces cycle")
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
        // Before the first tick, so it is copied once (#1688).
        ring.publish(byte: 7)
        renderer.start()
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

    // MARK: Adaptive timer (#347)

    @Test func twoAdvancesInTheWindowEnterOversamplingAndItEndsWhenTheFramesStop() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer, activeWindow: .seconds(1))
        defer { renderer.stop() }
        renderer.start()
        #expect(!renderer.isOversampling)
        // Keep publishing until the timer has seen two advances in one window (a loaded machine can stretch gaps).
        // Sticky evidence of entering: `activeTicks` only grows, and the tick that ends the mode counts itself first.
        // Sampling `isOversampling` instead misses a mode that lasts one `activeWindow` (1 s) when this thread stalls (#375).
        var byte: UInt8 = 0
        while renderer.stats.activeTicks == 0 {
            byte &+= 1
            ring.publish(byte: byte)
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(renderer.stats.activeTicks > 0, "entered oversampling")
        #expect(await waitUntil { !renderer.isOversampling })
        let settled = renderer.stats.activeTicks
        try await Task.sleep(for: .milliseconds(100))
        #expect(renderer.stats.activeTicks == settled, "idle again: no more active ticks")
    }

    @Test func aLoneHeartbeatFrameNeverOversamples() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        defer { renderer.stop() }
        renderer.start()
        // The first tick opens the ring and sees its counter: only after that is a publish an advance.
        #expect(await waitUntil { renderer.stats.ticks > 0 })
        for byte in UInt8(1)...2 {
            ring.publish(byte: byte)
            // `activeTicks` is sticky evidence of a mode a stalled sample of `isOversampling` could miss (#375).
            #expect(await staysFalse(for: .milliseconds(400)) { renderer.isOversampling || renderer.stats.activeTicks > 0 })
        }
        #expect(renderer.stats.activeTicks == 0)
    }

    /// Opening a ring that already has frames is a first sight, not an advance: one later publish (a static guest's
    /// heartbeat landing right after the open) must not enter the 500 Hz burst.
    @Test func openingAPublishedRingAndOneLaterAdvanceNeverOversamples() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        ring.publish(byte: 1)
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        defer { renderer.stop() }
        renderer.start()
        #expect(await waitUntil { renderer.stats.ringFrames == 1 })
        ring.publish(byte: 2)
        #expect(await waitUntil { renderer.stats.ringFrames == 2 })
        #expect(!renderer.isOversampling)
        #expect(renderer.stats.activeTicks == 0)
    }

    @Test func anIdleRingTicksNoFasterThanTheIdleInterval() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        defer { renderer.stop() }
        renderer.start()
        #expect(await waitUntil { renderer.stats.ticks > 0 })
        ring.publish(byte: 1)
        try await Task.sleep(for: .milliseconds(100))
        let before = renderer.stats
        let started = ContinuousClock.now
        try await Task.sleep(for: .milliseconds(500))
        let delta = renderer.stats.delta(since: before)
        // Measured, not assumed: a loaded machine stretches the sleep. Idle cadence is 60/s (<= 40 in a clean 0.5 s).
        let elapsed = Double((ContinuousClock.now - started).components.seconds)
            + Double((ContinuousClock.now - started).components.attoseconds) * 1e-18
        #expect(Double(delta.ticks) <= elapsed * 66 + 2, "ticks \(delta.ticks) in \(elapsed) s")
        #expect(delta.activeTicks == 0)
    }

    @Test func aBurstOfFramesStillPresentsTheLatest() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        defer { renderer.stop() }
        renderer.start()
        // Wait for the ring to be opened and a first frame shown, so the burst's count does not depend on tick timing.
        ring.publish(byte: 1)
        #expect(await waitUntil { shows(layer, byte: 1) })
        // Frames spread over the renderer's ticks (each lands after a tick that may already oversample), then ten at once.
        for byte in UInt8(2)...20 {
            ring.publish(byte: byte)
            let ticks = renderer.stats.ticks
            _ = await waitUntil { renderer.stats.ticks > ticks }
        }
        for byte in UInt8(21)...30 { ring.publish(byte: byte) }
        #expect(await waitUntil { shows(layer, byte: 30) })
        #expect(renderer.stats.ringFrames == 30)
    }

    // MARK: Stats (#347)

    @Test func statsCountCopiesRingFramesAndPresentsForPublishedFrames() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        defer { renderer.stop() }
        // Exact counts need no publish between a tick's counter read and its copy (that frame is copied twice, #755):
        // frame 1 is in the ring before the first tick, each later one lands after the previous counter was consumed,
        // so a racing tick sees an unchanged counter and copies nothing.
        ring.publish(byte: 1)
        renderer.start()
        for byte in UInt8(1)...5 {
            if byte > 1 { ring.publish(byte: byte) }
            #expect(await waitUntil { shows(layer, byte: byte) })
        }
        let stats = renderer.stats
        #expect(stats.copies == 5)
        #expect(stats.ringFrames == 5)
        #expect(stats.presents == 5)
        #expect(stats.droppedPresents == 0)
        #expect(stats.tornOrEmpty == 0)
        #expect(stats.ticks >= 5)
        #expect(stats.copySecondsTotal > 0)
        #expect(stats.copySecondsMax > 0)
        #expect(stats.copySecondsMax <= stats.copySecondsTotal)
        #expect(stats.presentLatencySecondsTotal > 0)
        #expect(stats.presentLatencySecondsMax > 0)
        #expect(stats.presentLatencySecondsMax <= stats.presentLatencySecondsTotal)
    }

    @Test func framesSkippedBetweenTicksStillCountAsRingFrames() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        defer { renderer.stop() }
        ring.publish(byte: 1)
        renderer.start()
        #expect(await waitUntil { shows(layer, byte: 1) })
        // Four publishes with no await in between: no tick can run on this thread's behalf, but the timer queue can
        // observe any prefix; whatever it sees, the counter delta keeps the total.
        for byte in UInt8(2)...5 { ring.publish(byte: byte) }
        #expect(await waitUntil { shows(layer, byte: 5) })
        let stats = renderer.stats
        #expect(stats.ringFrames == 5)
        #expect(stats.copies >= 2)
        #expect(stats.copies <= 5)
    }

    @Test func aTornRingCountsTornOrEmptyUntilAStableFrameLands() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        defer { renderer.stop() }
        renderer.start()
        ring.setSeq(1, slot: 0)
        #expect(await waitUntil { renderer.stats.tornOrEmpty >= 2 })
        var stats = renderer.stats
        #expect(stats.copies == 0)
        #expect(stats.presents == 0)
        #expect(layer.contents == nil)
        ring.publish(byte: 8)
        #expect(await waitUntil { shows(layer, byte: 8) })
        stats = renderer.stats
        // Ticks keep retrying the unconsumed counter: one mid-copy when the publish lands copies 8 under the old
        // counter, so the next tick copies it again (#755).
        #expect((1...2).contains(stats.copies))
        #expect(stats.presents == stats.copies)
    }

    @Test func aBackSurfaceStillInUseCountsInUseSkips() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        defer { renderer.stop() }
        ring.publish(byte: 1)
        renderer.start()
        #expect(await waitUntil { shows(layer, byte: 1) })
        let first = try #require(surface(layer))
        // Surfaces cycle: after one full round the next back surface is `first`.
        let round = UInt8(RingRenderer.surfaceCount)
        for byte in UInt8(2)...round {
            ring.publish(byte: byte)
            #expect(await waitUntil { shows(layer, byte: byte) })
        }
        #expect(renderer.stats.inUseSkips == 0)
        // Core Animation still holds `first`.
        first.incrementUseCount()
        defer { first.decrementUseCount() }
        ring.publish(byte: round + 1)
        #expect(await waitUntil { shows(layer, byte: round + 1) })
        #expect(renderer.stats.inUseSkips == RingRenderer.maxInUseSkips, "waits the bounded number of ticks, then writes")
        #expect(renderer.stats.copies == Int(round) + 1)
    }

    @Test func theSnapshotSurvivesStopAndRebindAndKeepsCounting() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        ring.publish(byte: 1)
        renderer.start()
        #expect(await waitUntil { shows(layer, byte: 1) })
        renderer.rebind(ringName: TestRing.makeName())
        renderer.stop()
        renderer.stop()
        let stopped = renderer.stats
        #expect(stopped.copies == 1)
        #expect(stopped.ticks >= 1)
        try await Task.sleep(for: .milliseconds(100))
        #expect(renderer.stats == stopped, "no timer, nothing moves; counters are not reset by stop")
        let idle = renderer.stats.delta(since: stopped)
        #expect(idle.ticks == 0 && idle.copies == 0 && idle.presents == 0 && idle.copySecondsTotal == 0)
        renderer.start()
        #expect(await waitUntil { renderer.stats.ticks > stopped.ticks })
        #expect(renderer.stats.copies == 1)
    }

    @Test func deltaSubtractsCountersAndKeepsTheCumulativeMaxima() {
        let earlier = RingRenderer.Stats(ticks: 10, ringFrames: 8, copies: 7, copySecondsTotal: 0.5, copySecondsMax: 0.2)
        let later = RingRenderer.Stats(ticks: 25, ringFrames: 20, copies: 18, tornOrEmpty: 2, presents: 17,
                                       copySecondsTotal: 1.5, copySecondsMax: 0.3, presentLatencySecondsMax: 0.1,
                                       tickLatenessSecondsMax: 0.05)
        let delta = later.delta(since: earlier)
        #expect(delta.ticks == 15)
        #expect(delta.ringFrames == 12)
        #expect(delta.copies == 11)
        #expect(delta.tornOrEmpty == 2)
        #expect(delta.presents == 17)
        #expect(delta.copySecondsTotal == 1.0)
        #expect(delta.copySecondsMax == 0.3)
        #expect(delta.presentLatencySecondsMax == 0.1)
        #expect(delta.tickLatenessSecondsMax == 0.05)
    }

    /// The main queue cannot run while this test blocks it, so the copy's present is still queued when `rebind` bumps
    /// the generation: the block then drops itself.
    @Test func aPresentQueuedBeforeARebindCountsAsDropped() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let layer = CALayer()
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        defer { renderer.stop() }
        ring.publish(byte: 1)
        renderer.start()
        blockUntilCopied(renderer)
        #expect(renderer.stats.copies == 1)
        renderer.rebind(ringName: TestRing.makeName())
        #expect(await waitUntil { renderer.stats.droppedPresents == 1 })
        #expect(renderer.stats.presents == 0)
        #expect(layer.contents == nil)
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
        // A heartbeat on every check of the window.
        #expect(await staysFalse(for: .milliseconds(700)) {
            ring.heartbeat()
            return replaced.count != 0
        })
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
        var last = ContinuousClock.now
        var maxGap = Duration.zero
        // A heartbeat on every check of the window, its gaps measured.
        _ = await staysFalse(for: .milliseconds(1500)) {
            ring.heartbeat()
            let now = ContinuousClock.now
            maxGap = max(maxGap, now - last)
            last = now
            return lost.count != 0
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

    /// The interval is out of reach so the successor (still until published) is never legitimately reported lost however
    /// long the test is stalled (#406: 5 s was reached under full-suite load). The successor's first copy comes from a
    /// later tick on the renderer's serial queue, so once it is seen the decision tick's delivery check has run.
    @Test func aRebindBetweenTheLostDecisionAndTheCallbackSuppressesIt() async throws {
        let successor = try TestRing()
        defer { successor.close() }
        let lost = Instants()
        let renderer = RingRenderer(ringName: TestRing.makeName(), layer: CALayer(), retryInterval: .milliseconds(30),
                                    staleReopenInterval: .seconds(3600), onRingLost: { lost.record() })
        defer { renderer.stop() }
        let decided = Counter()
        renderer.beforeCallbackDelivery = {
            if decided.count == 0 { renderer.rebind(ringName: successor.name) }
            decided.bump()
        }
        renderer.start()
        #expect(await waitUntil { decided.count >= 1 })
        successor.publish(byte: 1)
        #expect(await waitUntil { renderer.stats.copies >= 1 })
        #expect(decided.count == 1, "only the stale decision was made")
        #expect(lost.count == 0, "stale decision dropped")
    }
}

/// Spins the calling thread (the main queue stays blocked, so it cannot suspend) until the renderer has copied a frame
/// (the copy runs on the renderer's own thread: milliseconds unless the machine stalls) or the test's time limit
/// cancelled its task (no wall-clock deadline of its own: the caller's count check then fails).
private func blockUntilCopied(_ renderer: RingRenderer) {
    while renderer.stats.copies == 0, !Task.isCancelled { Thread.sleep(forTimeInterval: 0.002) }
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
