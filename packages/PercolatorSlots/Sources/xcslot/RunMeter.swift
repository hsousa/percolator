import Darwin
import Dispatch
import Foundation
import Slots
import Synchronization

/// What a queued run cost, for its `RunHistory` record (#683): CPU of the reaped descendants (`RUSAGE_CHILDREN` delta
/// across the run) and the peak of the tree's summed physical footprint, sampled on its own thread every `interval`
/// (also with the watchdog off). `stop()` runs before the child is reaped (`supervise`'s `beforeReap`), so a sample never
/// walks a recycled pid. With a `timeline`, also a `TimelineSample` every `timeline.sampleInterval` (tree CPU share since
/// the previous one, footprint, process count; the first tick at spawn is only the CPU baseline).
final class RunMeter: Sendable {
    private let interval: Double
    private let timeline: TimelineRecorder?
    private let cpuBefore: Double
    private let peak = Atomic<UInt64>(0)
    private let stopped = Atomic<Bool>(false)
    private let started = Atomic<Bool>(false)
    private let wake = DispatchSemaphore(value: 0)
    private let done = DispatchSemaphore(value: 0)

    /// Call before spawning the child (the CPU baseline).
    init(interval: Double, timeline: TimelineRecorder? = nil) {
        self.interval = interval
        self.timeline = timeline
        cpuBefore = Self.childrenCPUSeconds()
    }

    func start(child pid: pid_t) {
        started.store(true, ordering: .relaxed)
        let wait = min(interval, timeline?.sampleInterval ?? interval, 3600)
        let thread = Thread { [self] in
            var baseline: (at: ContinuousClock.Instant, cpu: [Int32: UInt64])?
            while !stopped.load(ordering: .acquiring) {
                let pids = ProcessTree.pids(root: pid)
                let total = pids.reduce(UInt64(0)) { $0 &+ (ProcessTree.footprint($1) ?? 0) }
                var current = peak.load(ordering: .relaxed)
                while total > current {
                    let (exchanged, original) = peak.compareExchange(expected: current, desired: total, ordering: .relaxed)
                    if exchanged { break }
                    current = original
                }
                if let timeline {
                    let now = ContinuousClock.now
                    if baseline == nil || baseline.map({ seconds($0.at.duration(to: now)) >= timeline.sampleInterval * 0.95 }) == true {
                        var cpu: [Int32: UInt64] = [:]
                        for pid in pids { cpu[pid] = ProcessTree.cpuNanoseconds(pid) }
                        if let baseline {
                            let percent = TimelineSample.cpuPercent(previous: baseline.cpu, current: cpu, elapsed: seconds(baseline.at.duration(to: now)))
                            timeline.sample(TimelineSample(at: Date(), cpuPercent: percent, footprintBytes: total, processes: pids.count))
                        }
                        baseline = (now, cpu)
                    }
                }
                _ = wake.wait(timeout: .now() + .nanoseconds(Int(wait * 1e9)))
            }
            done.signal()
        }
        thread.name = "xcslot.meter"
        thread.start()
    }

    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// Stops sampling (waits for a sample in progress, bounded). Idempotent.
    func stop() {
        guard !stopped.exchange(true, ordering: .acquiringAndReleasing), started.load(ordering: .relaxed) else { return }
        wake.signal()
        _ = done.wait(timeout: .now() + 5)
    }

    var peakBytes: UInt64? {
        let value = peak.load(ordering: .relaxed)
        return value > 0 ? value : nil
    }

    /// CPU seconds of descendants reaped since `init` (call after the reap).
    var cpuSeconds: Double { max(0, Self.childrenCPUSeconds() - cpuBefore) }

    private static func childrenCPUSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_CHILDREN, &usage) == 0 else { return 0 }
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}
