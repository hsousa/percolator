#if os(macOS)
import CoreVideo
import Foundation
import IOSurface
import QuartzCore
import Synchronization

/// Shows a local simulator's shm frame ring (`RingReader`) on a `CALayer` (#289, This Mac only: remote hosts get the
/// video lane). A user-initiated-queue timer (robust headless, unlike a display link; it is the display path, and a
/// utility queue was starved under load) re-reads the header: every 16.667 ms (4 ms leeway) while the guest is static, and
/// every 2 ms (no leeway) once `frameCounter` moved twice within `activeWindow` (250 ms) until it has been quiet that long
/// (#347): a free-running 60 Hz timer beats against the writer's 60 Hz clock, a tick before a publish sees nothing and
/// the next sees two frames merged, so ~1 in 6 frames was never presented. The worker's 1 s heartbeat on a static
/// screen is a lone advance and never oversamples. Each extra tick costs a lock + header read; the copy happens only
/// when the counter moved. Stale/epoch/lost windows are time based, not tick counts. When
/// `frameCounter` moved, the latest STABLE slot is copied into the back one of two reused BGRA `IOSurface`s (the ring's
/// size; skipped once or twice while Core Animation still holds it), which becomes `layer.contents` on the main queue.
/// Mapped ring memory is never handed to Core Animation. Ring missing/unmappable → last frame kept, re-open every
/// `retryInterval` (1 s). Epoch in the header ≠ the one at open (the worker retired the ring) → `onRingReplaced` once
/// per new epoch; the owner re-attaches and calls `rebind(ringName:)` (the renderer never re-attaches itself). A ring
/// that vanishes without that stamp (worker crashed; the old mapping stays readable but frozen): `frameCounter` still
/// for `staleReopenInterval` (3 s; the worker's heartbeat moves it every second even on a static screen) → the name is
/// opened afresh; a different ring (header differs from the frozen mapping's) → `onRingReplaced` once for it. The same
/// ring (dead pump, crashed worker) or the name gone → `onRingLost`, as is an open that fails `notFound` on a retry
/// (name unlinked before the first open, stale name); last frame kept. `onRingLost` is rate-limited to once per
/// `staleReopenInterval` until the next `rebind` (which re-arms it); never while the counter advances, never after
/// `onRingReplaced` for the same mapping. The owner re-attaches (idempotent; relaunches a dead worker) and rebinds.
/// Callbacks are decided under the lock and delivered outside it; one decided before a `rebind` is dropped
/// (generation re-check). Frames
/// are never rotated: `orientationDegrees` (clockwise) is exposed and passed to `onFrame` for the view to apply.
/// `stop()` halts, closes the mapping, drops presents still queued; idempotent; `start()` again resumes; deinit stops.
public final class RingRenderer: @unchecked Sendable {
    public let layer: CALayer
    private let onRingReplaced: (@Sendable () -> Void)?
    private let onRingLost: (@Sendable () -> Void)?
    private let onFrame: (@MainActor @Sendable (Int) -> Void)?
    private let retryInterval: Duration
    private let staleReopenInterval: Duration
    private let activeWindow: Duration
    static let idleInterval = DispatchTimeInterval.microseconds(16_667)
    static let activeInterval = DispatchTimeInterval.milliseconds(2)
    static let activeLeeway = DispatchTimeInterval.microseconds(500)
    private let queue = DispatchQueue(label: "com.butitworks.percolator.ring-renderer", qos: .userInitiated)
    private let orientation = Atomic<Int>(0)

    private let lock = NSLock()
    // Guarded by `lock`.
    private var ringName: String
    private var timer: DispatchSourceTimer?
    private var reader: RingReader?
    private var attachedEpoch: UInt32 = 0
    private var reportedEpoch: UInt32?
    private var reportedReopen = false
    private var observedCounter: UInt64?
    private var lastAdvance = ContinuousClock.now
    private var lastCounter: UInt64?
    private var nextOpen: ContinuousClock.Instant?
    /// Consecutive `notFound` opens since the last open/rebind (the first may race the worker creating the name).
    private var missingOpens = 0
    /// When `onRingLost` was last decided; nil = armed (cleared by `rebind`/`stop`).
    private var lastLost: ContinuousClock.Instant?
    private var beforeDelivery: (@Sendable () -> Void)?
    private var presentObserver: (@Sendable (ContinuousClock.Instant) -> Void)?
    private weak var mirrorTarget: SimulatorPictureMirror?
    private var surfaces: [IOSurface] = []
    private var front = 0
    private var inUseSkips = 0
    /// Bumped by `stop` and `rebind`: a present queued before it is dropped.
    private var generation = 0
    private var counters = Stats()
    /// When the previous tick entered `tick()`; nil after `start`/`stop` (the first tick has no gap).
    private var lastTickAt: ContinuousClock.Instant?
    /// When `frameCounter` last moved (nil = not since open/rebind/stop).
    private var lastMove: ContinuousClock.Instant?
    /// Oversampling until this instant; nil = idle mode.
    private var activeUntil: ContinuousClock.Instant?

    /// Back surface still used by Core Animation: wait at most this many ticks, then write anyway.
    static let maxInUseSkips = 2
    /// Reused BGRA surfaces: Core Animation holds the shown one and the one committed before it for up to a refresh,
    /// so two left the writer waiting on `isInUse` for ~1 in 5 frames at 120 Hz (#347).
    static let surfaceCount = 4

    /// Cumulative counters since this renderer was made (#347; never reset by `stop`/`start`/`rebind`). A sampler
    /// takes `stats` twice and `delta(since:)`.
    public struct Stats: Equatable, Sendable {
        /// Timer fires (while running).
        public var ticks = 0
        /// Of `ticks`, those that fired in the oversampling mode (#347).
        public var activeTicks = 0
        /// Distinct `frameCounter` values seen = worker publishes as observed: each move adds its delta, so frames
        /// skipped between ticks count; the first sight of a mapping counts 1 if its counter is above 0.
        public var ringFrames = 0
        /// Successful `copyLatestStable` calls. Not exactly one per frame: a frame published between a tick's counter
        /// read and its copy is copied under the older counter, then again next tick (#755).
        public var copies = 0
        /// Copies that returned nil (torn or nothing stable); retried next tick.
        public var tornOrEmpty = 0
        /// Ticks that skipped the copy because the back surface was still in use by Core Animation.
        public var inUseSkips = 0
        /// Main-queue blocks that assigned `layer.contents`.
        public var presents = 0
        /// Main-queue blocks skipped because `stop`/`rebind` bumped the generation.
        public var droppedPresents = 0
        /// Wall time of surface lock + copy + unlock, successful copies only.
        public var copySecondsTotal = 0.0
        public var copySecondsMax = 0.0
        /// Copy end to the main-queue assignment, presents only.
        public var presentLatencySecondsTotal = 0.0
        public var presentLatencySecondsMax = 0.0
        /// Worst `(gap since the previous tick) - (the mode's interval: 16.667 ms idle, 2 ms oversampling)`, 0 when never late.
        public var tickLatenessSecondsMax = 0.0

        /// Counters and totals since `earlier`; the `*Max` fields are not differenceable and keep this snapshot's
        /// cumulative maximum.
        public func delta(since earlier: Stats) -> Stats {
            var result = self
            result.ticks -= earlier.ticks
            result.activeTicks -= earlier.activeTicks
            result.ringFrames -= earlier.ringFrames
            result.copies -= earlier.copies
            result.tornOrEmpty -= earlier.tornOrEmpty
            result.inUseSkips -= earlier.inUseSkips
            result.presents -= earlier.presents
            result.droppedPresents -= earlier.droppedPresents
            result.copySecondsTotal -= earlier.copySecondsTotal
            result.presentLatencySecondsTotal -= earlier.presentLatencySecondsTotal
            return result
        }
    }

    /// Whether the timer runs (between `start` and `stop`; test seam).
    var isRunning: Bool { lock.withLock { timer != nil } }

    /// Whether the timer is in the oversampling mode right now (test seam).
    var isOversampling: Bool { lock.withLock { activeUntil != nil } }

    /// Test seam: called on the main queue right after each `layer.contents` assignment, with the assignment time.
    var onPresent: (@Sendable (ContinuousClock.Instant) -> Void)? {
        get { lock.withLock { presentObserver } }
        set { lock.withLock { presentObserver = newValue } }
    }

    /// Shows each presented frame on more layers too (#292: a foldable's bent panel); held weakly.
    var mirror: SimulatorPictureMirror? {
        get { lock.withLock { mirrorTarget } }
        set { lock.withLock { mirrorTarget = newValue } }
    }

    /// Snapshot of the counters (under the lock).
    public var stats: Stats { lock.withLock { counters } }

    /// Test seam: runs between deciding `onRingReplaced`/`onRingLost` and delivering it (outside the lock).
    var beforeCallbackDelivery: (@Sendable () -> Void)? {
        get { lock.withLock { beforeDelivery } }
        set { lock.withLock { beforeDelivery = newValue } }
    }

    public init(ringName: String, layer: CALayer, retryInterval: Duration = .seconds(1),
                staleReopenInterval: Duration = .seconds(3), activeWindow: Duration = .milliseconds(250),
                onRingReplaced: (@Sendable () -> Void)? = nil,
                onRingLost: (@Sendable () -> Void)? = nil, onFrame: (@MainActor @Sendable (Int) -> Void)? = nil) {
        self.ringName = ringName
        self.layer = layer
        self.retryInterval = retryInterval
        self.staleReopenInterval = staleReopenInterval
        self.activeWindow = activeWindow
        self.onRingReplaced = onRingReplaced
        self.onRingLost = onRingLost
        self.onFrame = onFrame
    }

    deinit { stop() }

    /// Clockwise degrees from the ring header (last read).
    public var orientationDegrees: Int { orientation.load(ordering: .relaxed) }

    public func start() {
        lock.withLock {
            guard timer == nil else { return }
            lastTickAt = nil
            let source = DispatchSource.makeTimerSource(queue: queue)
            activeUntil = nil
            source.schedule(deadline: .now(), repeating: Self.idleInterval, leeway: .milliseconds(4))
            source.setEventHandler { [weak self] in self?.tick() }
            timer = source
            source.resume()
        }
    }

    public func stop() {
        lock.withLock {
            timer?.cancel()
            timer = nil
            lastTickAt = nil
            activeUntil = nil
            closeReader()
        }
    }

    /// Follows another ring (the owner re-attached after `onRingReplaced`/`onRingLost`, or a new device; the same name
    /// reopens it): the old mapping is closed, the last frame stays until the new ring publishes; `onRingLost` re-armed.
    public func rebind(ringName: String) {
        lock.withLock {
            closeReader()
            self.ringName = ringName
            nextOpen = nil
            missingOpens = 0
            lastLost = nil
        }
    }

    private func closeReader() {
        reader?.close()
        reader = nil
        lastMove = nil
        setOversampling(until: nil)
        lastCounter = nil
        reportedEpoch = nil
        reportedReopen = false
        observedCounter = nil
        generation += 1
    }

    /// Switches the running timer between the idle and the oversampling cadence (no-op when already there). Called under
    /// `lock`; `DispatchSourceTimer.schedule` may be called again on a running timer.
    private func setOversampling(until deadline: ContinuousClock.Instant?) {
        let wasActive = activeUntil != nil
        activeUntil = deadline
        guard let timer, wasActive != (deadline != nil) else { return }
        if deadline != nil {
            timer.schedule(deadline: .now() + Self.activeInterval, repeating: Self.activeInterval, leeway: Self.activeLeeway)
        } else {
            timer.schedule(deadline: .now() + Self.idleInterval, repeating: Self.idleInterval, leeway: .milliseconds(4))
        }
    }

    /// Whether `onRingLost` may fire now (armed, or an interval since the last one); records it. Called under `lock`.
    private func decideLost(now: ContinuousClock.Instant) -> Bool {
        guard onRingLost != nil else { return false }
        if let lastLost, now - lastLost < staleReopenInterval { return false }
        lastLost = now
        return true
    }

    private struct Present: @unchecked Sendable {
        let surface: IOSurface
        let generation: Int
        let orientation: Int
        let copiedAt: ContinuousClock.Instant
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) * 1e-18
    }

    /// Records the gap since the previous tick against the mode's interval. Called under `lock`.
    private func noteTickLateness(entered: ContinuousClock.Instant, oversampling: Bool) {
        if let lastTickAt {
            let nominal = Self.seconds(oversampling ? Self.activeInterval : Self.idleInterval)
            let late = Self.seconds(entered - lastTickAt) - nominal
            counters.tickLatenessSecondsMax = max(counters.tickLatenessSecondsMax, late)
        }
        lastTickAt = entered
    }

    /// `frameCounter` changed to `counter`: counts the frames and drives the oversampling switch. The first sight of a
    /// mapping is not an advance (it sets no move timestamp), so open + one later advance never oversamples. A second
    /// advance within the window = frames are streaming; a lone one (heartbeat) is not. Called under `lock`.
    private func observeAdvance(to counter: UInt64, now: ContinuousClock.Instant) {
        let previous = observedCounter
        counters.ringFrames += previous.map { Int(truncatingIfNeeded: counter &- $0) } ?? (counter > 0 ? 1 : 0)
        observedCounter = counter
        lastAdvance = now
        guard previous != nil else { return }
        if let lastMove, now - lastMove < activeWindow { setOversampling(until: now + activeWindow) }
        lastMove = now
    }

    private static func seconds(_ interval: DispatchTimeInterval) -> Double {
        switch interval {
        case .seconds(let value): Double(value)
        case .milliseconds(let value): Double(value) * 1e-3
        case .microseconds(let value): Double(value) * 1e-6
        case .nanoseconds(let value): Double(value) * 1e-9
        case .never: .infinity
        @unknown default: 0
        }
    }

    private func tick() {
        var replacedGeneration: Int?
        var lostGeneration: Int?
        var hook: (@Sendable () -> Void)?
        let entered = ContinuousClock.now
        let present: Present? = lock.withLock {
            hook = beforeDelivery
            guard timer != nil else { return nil }
            counters.ticks += 1
            let oversampling = activeUntil != nil
            if oversampling { counters.activeTicks += 1 }
            noteTickLateness(entered: entered, oversampling: oversampling)
            guard let reader = openedReader() else {
                setOversampling(until: nil)
                if missingOpens >= 2, decideLost(now: .now) { lostGeneration = generation }
                return nil
            }
            let header = reader.header
            orientation.store(header.orientationDegrees, ordering: .relaxed)
            if header.epoch != attachedEpoch, reportedEpoch != header.epoch {
                reportedEpoch = header.epoch
                replacedGeneration = generation
            }
            let now = ContinuousClock.now
            if header.frameCounter != observedCounter {
                observeAdvance(to: header.frameCounter, now: now)
            } else if now - lastAdvance >= staleReopenInterval {
                lastAdvance = now
                switch probeName(than: reader) {
                case .replaced: replacedGeneration = generation
                case .lost: if reportedEpoch == nil, !reportedReopen, decideLost(now: now) { lostGeneration = generation }
                case .unchanged: break
                }
            }
            if let activeUntil, now >= activeUntil { setOversampling(until: nil) }
            guard header.frameCounter != lastCounter else { return nil }
            guard let back = backSurface(width: header.width, height: header.height) else {
                return nil
            }
            let copyStart = ContinuousClock.now
            back.lock(options: [], seed: nil)
            let copied = reader.copyLatestStable(into: back.baseAddress, bytesPerRow: back.bytesPerRow, rows: back.height)
            back.unlock(options: [], seed: nil)
            let copiedAt = ContinuousClock.now
            // Nothing stable yet (or a torn read): retried next tick, the counter is not consumed.
            guard let copied else {
                counters.tornOrEmpty += 1
                return nil
            }
            let took = Self.seconds(copiedAt - copyStart)
            counters.copies += 1
            counters.copySecondsTotal += took
            counters.copySecondsMax = max(counters.copySecondsMax, took)
            lastCounter = header.frameCounter
            front = (front + 1) % surfaces.count
            inUseSkips = 0
            return Present(surface: back, generation: generation, orientation: copied.orientationDegrees,
                           copiedAt: copiedAt)
        }
        if let replacedGeneration {
            hook?()
            // A `rebind` since the decision made it stale.
            if lock.withLock({ generation == replacedGeneration }) { onRingReplaced?() }
        }
        if let lostGeneration {
            hook?()
            if lock.withLock({ generation == lostGeneration }) { onRingLost?() }
        }
        guard let present else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            var observer: (@Sendable (ContinuousClock.Instant) -> Void)?
            var mirror: SimulatorPictureMirror?
            let current = self.lock.withLock { () -> Bool in
                observer = self.presentObserver
                mirror = self.mirrorTarget
                guard self.generation == present.generation else {
                    self.counters.droppedPresents += 1
                    return false
                }
                let latency = Self.seconds(ContinuousClock.now - present.copiedAt)
                self.counters.presents += 1
                self.counters.presentLatencySecondsTotal += latency
                self.counters.presentLatencySecondsMax = max(self.counters.presentLatencySecondsMax, latency)
                return true
            }
            guard current else { return }
            MainActor.assumeIsolated {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.layer.contents = present.surface
                CATransaction.commit()
                mirror?.show(present.surface)
                self.onFrame?(present.orientation)
                observer?(ContinuousClock.now)
            }
        }
    }

    /// The mapped ring, opening it when due. Called under `lock`.
    private func openedReader() -> RingReader? {
        if let reader { return reader }
        let now = ContinuousClock.now
        if let nextOpen, now < nextOpen { return nil }
        do {
            let opened = try RingReader(name: ringName)
            reader = opened
            attachedEpoch = opened.header.epoch
            reportedEpoch = nil
            reportedReopen = false
            observedCounter = nil
            lastCounter = nil
            nextOpen = nil
            missingOpens = 0
            lastAdvance = now
            return opened
        } catch {
            nextOpen = now + retryInterval
            if error as? RingReaderError == .notFound { missingOpens += 1 } else { missingOpens = 0 }
            return nil
        }
    }

    private enum NameProbe { case replaced, lost, unchanged }

    /// What the name holds now that `mapped` froze: another ring (`replaced`, reported once until the next open/rebind),
    /// the same ring or nothing (`lost`), or `unchanged` (a replacement already reported, or the mapping moved meanwhile). A reopened
    /// shm object has no usable fstat identity on macOS (device/inode read 0), so "another ring" = its header differs
    /// from the frozen mapping's, which only a different object can show: the old header is read before and after the
    /// new one and must not have moved (same object advancing in between is neither). Called under `lock`.
    private func probeName(than mapped: RingReader) -> NameProbe {
        guard !reportedReopen else { return .unchanged }
        guard let fresh = try? RingReader(name: ringName) else { return .lost }
        defer { fresh.close() }
        let before = mapped.header
        let candidate = fresh.header
        let after = mapped.header
        guard before.frameCounter == after.frameCounter, before.epoch == after.epoch else { return .unchanged }
        guard candidate.frameCounter != before.frameCounter || candidate.epoch != before.epoch else { return .lost }
        reportedReopen = true
        return .replaced
    }

    /// The surface not on screen, (re)made at the ring's size; nil while Core Animation still holds it (bounded) or
    /// when it can't be made. Called under `lock`.
    private func backSurface(width: Int, height: Int) -> IOSurface? {
        if surfaces.first.map({ $0.width != width || $0.height != height }) ?? true {
            let made = (0..<Self.surfaceCount).compactMap { _ in Self.makeSurface(width: width, height: height) }
            guard made.count == Self.surfaceCount else { return nil }
            surfaces = made
            front = 1
        }
        let back = surfaces[(front + 1) % surfaces.count]
        if back.isInUse, inUseSkips < Self.maxInUseSkips {
            inUseSkips += 1
            counters.inUseSkips += 1
            return nil
        }
        return back
    }

    /// No explicit `bytesPerRow`: IOSurface picks a GPU-aligned stride. The ring's tight rows (1206 px = 4824 bytes) are
    /// not 16-aligned, Metal refuses such an IOSurface texture and Core Animation then draws nothing; the copy goes row
    /// by row into the surface's own stride.
    private static func makeSurface(width: Int, height: Int) -> IOSurface? {
        IOSurface(properties: [
            .width: width,
            .height: height,
            .bytesPerElement: 4,
            .pixelFormat: kCVPixelFormatType_32BGRA,
        ])
    }
}
#endif
