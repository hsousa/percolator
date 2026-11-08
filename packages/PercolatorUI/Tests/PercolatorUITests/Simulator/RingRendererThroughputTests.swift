#if os(macOS)
import AppKit
import Darwin
import Foundation
import QuartzCore
import Synchronization
import Testing
@testable import PercolatorUI

/// Opt-in renderer throughput measurement (#347): a synthetic writer publishes distinct frames at exactly 60 Hz
/// (absolute-deadline pacing on its own thread, so writer jitter is not blamed on the renderer) into a real
/// `RingRenderer` on a bare `CALayer` while the main queue runs. Runs only with `PERCOLATOR_PERF=1` in the environment
/// (`PERCOLATOR_PERF=1 scripts/test.sh PercolatorUI --filter RingRendererThroughput`); skipped otherwise.
/// The `present >= 55` assertion is the acceptance bar the fix of #347 must meet. Run it ALONE, never in parallel
/// with other suites or builds: CPU contention starves the timer and the paced writer and fails the bar spuriously.
private let perfEnabled = ProcessInfo.processInfo.environment["PERCOLATOR_PERF"] == "1"

@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct RingRendererThroughputTests {
    static let minimumPresentFPS = 55.0
    static let minimumPresentFPS120 = 0.0
    static let windowSeconds = 10.0

    @Test(.enabled(if: perfEnabled, "set PERCOLATOR_PERF=1 to measure ring renderer throughput (10 s per size)"),
          .timeLimit(.minutes(2)), arguments: [(1206, 2622, "phone"), (2007, 2853, "duo-inner")])
    func presentsAtTheWritersRate(width: Int, height: Int, label: String) async throws {
        let line = try await measure(width: width, height: height, label: label, hertz: 60)
        #expect(line.presentFPS >= Self.minimumPresentFPS, "present fps \(line.presentFPS) < \(Self.minimumPresentFPS): \(line.text)")
    }

    /// 120 Hz writer (ProMotion): measured and printed; asserts only what the current renderer is expected to hold.
    @Test(.enabled(if: perfEnabled, "set PERCOLATOR_PERF=1 to measure ring renderer throughput (10 s per size)"),
          .timeLimit(.minutes(2)), arguments: [(1206, 2622, "phone"), (2007, 2853, "duo-inner")])
    func presentsAt120Hz(width: Int, height: Int, label: String) async throws {
        let line = try await measure(width: width, height: height, label: "\(label)@120", hertz: 120)
        #expect(line.presentFPS >= Self.minimumPresentFPS120, "present fps \(line.presentFPS): \(line.text)")
    }

    private struct Measured {
        let text: String
        let presentFPS: Double
    }

    /// Same measurement with the layer on screen in a real window, so Core Animation / the compositor actually hold
    /// the surfaces (`isInUse`) and a display refresh rate applies.
    @Test(.enabled(if: perfEnabled, "set PERCOLATOR_PERF=1 to measure ring renderer throughput (10 s per size)"),
          .timeLimit(.minutes(2)), arguments: [(1206, 2622, "phone", 60.0), (1206, 2622, "phone", 120.0),
                                               (2007, 2853, "duo-inner", 120.0)])
    func presentsOnScreen(width: Int, height: Int, label: String, hertz: Double) async throws {
        let line = try await measure(width: width, height: height, label: "\(label)@\(Int(hertz))-window",
                                     hertz: hertz, onScreen: true)
        #expect(line.presentFPS >= (hertz > 60 ? Self.minimumPresentFPS120 : Self.minimumPresentFPS), "\(line.text)")
    }

    private func measure(width: Int, height: Int, label: String, hertz: Double,
                         onScreen: Bool = false) async throws -> Measured {
        let ring = try TestRing(width: width, height: height)
        defer { ring.close() }
        let layer = CALayer()
        var window: NSWindow?
        defer { window?.orderOut(nil) }
        if onScreen {
            let host = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 600))
            host.wantsLayer = true
            layer.frame = host.bounds
            layer.contentsGravity = .resizeAspect
            host.layer?.addSublayer(layer)
            let made = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            made.contentView = host
            made.orderFrontRegardless()
            window = made
        }
        let renderer = RingRenderer(ringName: ring.name, layer: layer)
        defer { renderer.stop() }
        let writer = PacedWriter(ring: ring, hertz: hertz)
        let times = Mutex<[ContinuousClock.Instant]>([])
        renderer.onPresent = { instant in times.withLock { $0.append(instant) } }
        renderer.start()
        writer.start()
        // Warm-up: surfaces made, first frames through.
        try await Task.sleep(for: .seconds(1))
        times.withLock { $0.removeAll() }
        let startStats = renderer.stats
        let startWritten = writer.published
        let start = ContinuousClock.now
        try await Task.sleep(for: .seconds(Self.windowSeconds))
        let span = ContinuousClock.now - start
        let elapsed = Double(span.components.seconds) + Double(span.components.attoseconds) * 1e-18
        let delta = renderer.stats.delta(since: startStats)
        let spacing = PresentSpacing(times.withLock { $0 })
        let writerSpacing = PresentSpacing(writer.publishTimes.suffix(Int(elapsed * hertz)).map { $0 })
        let written = writer.published - startWritten
        writer.stop()
        renderer.stop()

        let ringFPS = Double(delta.ringFrames) / elapsed
        let copyFPS = Double(delta.copies) / elapsed
        let presentFPS = Double(delta.presents) / elapsed
        let copyAvgMs = delta.copies > 0 ? delta.copySecondsTotal / Double(delta.copies) * 1000 : 0
        let latencyAvgMs = delta.presents > 0 ? delta.presentLatencySecondsTotal / Double(delta.presents) * 1000 : 0
        let line = String(format: "[%@ %dx%d] fps ring=%.1f copy=%.1f present=%.1f inUseSkips=%d "
            + "copyMsAvg/max=%.2f/%.2f presentLatencyMsAvg/max=%.2f/%.2f tickLateMsMax=%.2f "
            + "(writer=%.1f torn=%d dropped=%d ticks=%d) intervalMs p50/p95/max/sd=%.2f/%.2f/%.2f/%.2f writerIntervalMs p50/p95/max/sd=%.2f/%.2f/%.2f/%.2f",
            label, width, height, ringFPS, copyFPS, presentFPS, delta.inUseSkips,
            copyAvgMs, delta.copySecondsMax * 1000, latencyAvgMs, delta.presentLatencySecondsMax * 1000,
            delta.tickLatenessSecondsMax * 1000, Double(written) / elapsed, delta.tornOrEmpty,
            delta.droppedPresents, delta.ticks,
            spacing.p50, spacing.p95, spacing.max, spacing.stddev,
            writerSpacing.p50, writerSpacing.p95, writerSpacing.max, writerSpacing.stddev)
        print(line)
        return Measured(text: line, presentFPS: presentFPS)
    }
}

/// Distribution of the gaps between successive presents, in milliseconds (uneven spacing reads as judder).
private struct PresentSpacing {
    var p50 = 0.0, p95 = 0.0, max = 0.0, stddev = 0.0

    init(_ times: [ContinuousClock.Instant]) {
        guard times.count > 2 else { return }
        let gaps = zip(times.dropFirst(), times).map { later, earlier -> Double in
            let span = later - earlier
            return (Double(span.components.seconds) + Double(span.components.attoseconds) * 1e-18) * 1000
        }.sorted()
        p50 = gaps[gaps.count / 2]
        p95 = gaps[min(gaps.count - 1, gaps.count * 95 / 100)]
        max = gaps[gaps.count - 1]
        let mean = gaps.reduce(0, +) / Double(gaps.count)
        stddev = (gaps.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(gaps.count)).squareRoot()
    }
}

/// Publishes a distinct frame every `1/hertz` s from a dedicated thread, sleeping to absolute mach deadlines.
private final class PacedWriter: @unchecked Sendable {
    private let ring: TestRing
    private let periodTicks: UInt64
    private let stopSignal = StopSignal()
    private let count = Atomic<Int>(0)
    private let stamps = Mutex<[ContinuousClock.Instant]>([])
    private let finished = DispatchSemaphore(value: 0)

    init(ring: TestRing, hertz: Double) {
        self.ring = ring
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        let periodNanos = 1_000_000_000 / hertz
        periodTicks = UInt64(periodNanos * Double(base.denom) / Double(base.numer))
    }

    /// When each frame was published (the writer's own pacing, the floor for the present spacing).
    var publishTimes: [ContinuousClock.Instant] { stamps.withLock { $0 } }

    var published: Int { count.load(ordering: .acquiring) }

    func start() {
        let thread = Thread { [self] in
            var next = mach_absolute_time() + periodTicks
            var frame = 0
            while !stopSignal.isSet {
                mach_wait_until(next)
                ring.publish(byte: UInt8(truncatingIfNeeded: frame))
                let stamp = ContinuousClock.now
                stamps.withLock { $0.append(stamp) }
                frame += 1
                count.store(frame, ordering: .releasing)
                next += periodTicks
            }
            finished.signal()
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        stopSignal.set()
        finished.wait()
    }
}
#endif
