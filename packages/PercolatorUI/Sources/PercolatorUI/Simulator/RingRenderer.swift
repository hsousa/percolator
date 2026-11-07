#if os(macOS)
import CoreVideo
import Foundation
import IOSurface
import QuartzCore
import Synchronization

/// Shows a local simulator's shm frame ring (`RingReader`) on a `CALayer` (#289, This Mac only: remote hosts get the
/// video lane). A utility-queue timer (~60 Hz; robust headless, unlike a display link) re-reads the header; when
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
    private let interval: DispatchTimeInterval
    private let queue = DispatchQueue(label: "com.butitworks.percolator.ring-renderer", qos: .utility)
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
    private var surfaces: [IOSurface] = []
    private var front = 0
    private var inUseSkips = 0
    /// Bumped by `stop` and `rebind`: a present queued before it is dropped.
    private var generation = 0

    /// Back surface still used by Core Animation: wait at most this many ticks, then write anyway.
    static let maxInUseSkips = 2

    /// Test seam: runs between deciding `onRingReplaced`/`onRingLost` and delivering it (outside the lock).
    var beforeCallbackDelivery: (@Sendable () -> Void)? {
        get { lock.withLock { beforeDelivery } }
        set { lock.withLock { beforeDelivery = newValue } }
    }

    public init(ringName: String, layer: CALayer, retryInterval: Duration = .seconds(1),
                staleReopenInterval: Duration = .seconds(3), onRingReplaced: (@Sendable () -> Void)? = nil,
                onRingLost: (@Sendable () -> Void)? = nil, onFrame: (@MainActor @Sendable (Int) -> Void)? = nil) {
        self.ringName = ringName
        self.layer = layer
        self.retryInterval = retryInterval
        self.staleReopenInterval = staleReopenInterval
        self.onRingReplaced = onRingReplaced
        self.onRingLost = onRingLost
        self.onFrame = onFrame
        interval = .microseconds(16_667)
    }

    deinit { stop() }

    /// Clockwise degrees from the ring header (last read).
    public var orientationDegrees: Int { orientation.load(ordering: .relaxed) }

    public func start() {
        lock.withLock {
            guard timer == nil else { return }
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(4))
            source.setEventHandler { [weak self] in self?.tick() }
            timer = source
            source.resume()
        }
    }

    public func stop() {
        lock.withLock {
            timer?.cancel()
            timer = nil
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
        lastCounter = nil
        reportedEpoch = nil
        reportedReopen = false
        observedCounter = nil
        generation += 1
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
    }

    private func tick() {
        var replacedGeneration: Int?
        var lostGeneration: Int?
        var hook: (@Sendable () -> Void)?
        let present: Present? = lock.withLock {
            hook = beforeDelivery
            guard timer != nil else { return nil }
            guard let reader = openedReader() else {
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
                observedCounter = header.frameCounter
                lastAdvance = now
            } else if now - lastAdvance >= staleReopenInterval {
                lastAdvance = now
                switch probeName(than: reader) {
                case .replaced: replacedGeneration = generation
                case .lost: if reportedEpoch == nil, !reportedReopen, decideLost(now: now) { lostGeneration = generation }
                case .unchanged: break
                }
            }
            guard header.frameCounter != lastCounter else { return nil }
            guard let back = backSurface(width: header.width, height: header.height) else {
                return nil
            }
            back.lock(options: [], seed: nil)
            let copied = reader.copyLatestStable(into: back.baseAddress, bytesPerRow: back.bytesPerRow, rows: back.height)
            back.unlock(options: [], seed: nil)
            // Nothing stable yet (or a torn read): retried next tick, the counter is not consumed.
            guard let copied else { return nil }
            lastCounter = header.frameCounter
            front = (front + 1) % surfaces.count
            inUseSkips = 0
            return Present(surface: back, generation: generation, orientation: copied.orientationDegrees)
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
            guard let self, self.lock.withLock({ self.generation == present.generation }) else { return }
            MainActor.assumeIsolated {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.layer.contents = present.surface
                CATransaction.commit()
                self.onFrame?(present.orientation)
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
            let made = (0..<2).compactMap { _ in Self.makeSurface(width: width, height: height) }
            guard made.count == 2 else { return nil }
            surfaces = made
            front = 1
        }
        let back = surfaces[(front + 1) % surfaces.count]
        if back.isInUse, inUseSkips < Self.maxInUseSkips {
            inUseSkips += 1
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
