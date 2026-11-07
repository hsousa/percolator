import Foundation

/// What the ring pump did since its ring was started (issue #347 measurements). All durations are seconds, taken from
/// the pump's `RingPacing` clock (virtual in tests).
public struct RingPumpStats: Sendable, Equatable {
    /// Completed samples (a `nextFrame` that returned or threw).
    public var samples = 0
    /// Samples that wrote a new slot.
    public var published = 0
    /// `frameCounter` bumps without a new picture (an unchanged sample past the interval, or a `timedOut` sample).
    public var heartbeats = 0
    /// Samples memcmp-equal to the latest slot.
    public var unchanged = 0
    public var timeouts = 0
    public var busy = 0
    public var errors = 0
    /// `nextFrame` wall time.
    public var captureSecondsTotal = 0.0
    public var captureSecondsMax = 0.0
    /// `FrameScaler.fit` time (0 when unscaled).
    public var scaleSecondsTotal = 0.0
    public var scaleSecondsMax = 0.0
    /// `publish` (slot copy + header) time.
    public var publishSecondsTotal = 0.0
    public var publishSecondsMax = 0.0
    /// Actual wake - requested wake of the pacing sleep.
    public var sleepOvershootSecondsTotal = 0.0
    public var sleepOvershootSecondsMax = 0.0
    public var sleepOvershootCount = 0
    /// Time between successive sample starts.
    public var samplePeriodSecondsTotal = 0.0
    public var samplePeriodSecondsMax = 0.0
    public var samplePeriodCount = 0
    /// Waits that ended because the display reported damage (damage-driven pacing).
    public var damageWakes = 0
    /// Raw damage callbacks of the source (before coalescing; read at each damage wait): the guest's own redraw rate.
    public var damageEvents = 0
    /// 1 once the pump gave up on damage events (frames changed with no damage) and went back to polling.
    public var damageFallback = 0

    public init() {}

    static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    mutating func recordCapture(_ duration: Duration) {
        let value = max(0, Self.seconds(duration))
        captureSecondsTotal += value
        captureSecondsMax = max(captureSecondsMax, value)
    }

    mutating func recordScale(_ duration: Duration) {
        let value = max(0, Self.seconds(duration))
        scaleSecondsTotal += value
        scaleSecondsMax = max(scaleSecondsMax, value)
    }

    mutating func recordPublish(_ duration: Duration) {
        let value = max(0, Self.seconds(duration))
        publishSecondsTotal += value
        publishSecondsMax = max(publishSecondsMax, value)
        published += 1
    }

    mutating func recordOvershoot(_ duration: Duration) {
        let value = max(0, Self.seconds(duration))
        sleepOvershootSecondsTotal += value
        sleepOvershootSecondsMax = max(sleepOvershootSecondsMax, value)
        sleepOvershootCount += 1
    }

    mutating func recordPeriod(_ duration: Duration) {
        let value = max(0, Self.seconds(duration))
        samplePeriodSecondsTotal += value
        samplePeriodSecondsMax = max(samplePeriodSecondsMax, value)
        samplePeriodCount += 1
    }

    /// The `ringStats` reply fields: counts as integers, durations as `%.6f` seconds.
    func result(running: Bool, timings: CaptureTimings.Snapshot) -> [String: String] {
        func fixed(_ value: Double) -> String { String(format: "%.6f", value) }
        return [
            "running": running ? "true" : "false",
            "samples": String(samples), "published": String(published), "heartbeats": String(heartbeats),
            "unchanged": String(unchanged), "timeouts": String(timeouts), "busy": String(busy), "errors": String(errors),
            "captureSecondsTotal": fixed(captureSecondsTotal), "captureSecondsMax": fixed(captureSecondsMax),
            "scaleSecondsTotal": fixed(scaleSecondsTotal), "scaleSecondsMax": fixed(scaleSecondsMax),
            "publishSecondsTotal": fixed(publishSecondsTotal), "publishSecondsMax": fixed(publishSecondsMax),
            "sleepOvershootSecondsTotal": fixed(sleepOvershootSecondsTotal),
            "sleepOvershootSecondsMax": fixed(sleepOvershootSecondsMax),
            "sleepOvershootCount": String(sleepOvershootCount),
            "samplePeriodSecondsTotal": fixed(samplePeriodSecondsTotal),
            "samplePeriodSecondsMax": fixed(samplePeriodSecondsMax),
            "samplePeriodCount": String(samplePeriodCount),
            "lockSecondsTotal": fixed(timings.lockTotal), "lockSecondsMax": fixed(timings.lockMax),
            "packSecondsTotal": fixed(timings.packTotal), "packSecondsMax": fixed(timings.packMax),
            "packCount": String(timings.count),
            "damageWakes": String(damageWakes), "damageFallback": String(damageFallback),
            "damageEvents": String(damageEvents),
        ]
    }
}

/// Lock-guarded stats the pump writes and `ringStats` reads.
final class RingStatsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stats = RingPumpStats()

    var snapshot: RingPumpStats { lock.withLock { stats } }

    func update(_ body: (inout RingPumpStats) -> Void) { lock.withLock { body(&stats) } }
}

/// Real-time `IOSurfaceLock` wait and `FramePacker.pack` time of the live frame source (process-wide; reset when a ring
/// starts, so it also counts the `frame` op's captures: negligible next to the pump). Not on `FrameSource` because the
/// split lives inside the one capture call.
final class CaptureTimings: @unchecked Sendable {
    struct Snapshot: Equatable {
        var lockTotal = 0.0
        var lockMax = 0.0
        var packTotal = 0.0
        var packMax = 0.0
        var count = 0
    }

    static let shared = CaptureTimings()

    private let lock = NSLock()
    private var values = Snapshot()

    var snapshot: Snapshot { lock.withLock { values } }

    func reset() { lock.withLock { values = Snapshot() } }

    func record(lock lockSeconds: Double, pack packSeconds: Double) {
        lock.withLock {
            values.lockTotal += lockSeconds
            values.lockMax = max(values.lockMax, lockSeconds)
            values.packTotal += packSeconds
            values.packMax = max(values.packMax, packSeconds)
            values.count += 1
        }
    }
}
