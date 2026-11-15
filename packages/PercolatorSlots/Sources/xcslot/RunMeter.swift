import Darwin
import Dispatch
import Foundation
import Slots
import Synchronization

/// What a queued run cost, for its `RunHistory` record (#683): CPU of the reaped descendants (`RUSAGE_CHILDREN` delta
/// across the run) and the peak of the tree's summed physical footprint, sampled on its own thread every `interval`
/// (also with the watchdog off). `stop()` runs before the child is reaped (`supervise`'s `beforeReap`), so a sample never
/// walks a recycled pid.
final class RunMeter: Sendable {
    private let interval: Double
    private let cpuBefore: Double
    private let peak = Atomic<UInt64>(0)
    private let stopped = Atomic<Bool>(false)
    private let started = Atomic<Bool>(false)
    private let wake = DispatchSemaphore(value: 0)
    private let done = DispatchSemaphore(value: 0)

    /// Call before spawning the child (the CPU baseline).
    init(interval: Double) {
        self.interval = interval
        cpuBefore = Self.childrenCPUSeconds()
    }

    func start(child pid: pid_t) {
        started.store(true, ordering: .relaxed)
        let thread = Thread { [self] in
            while !stopped.load(ordering: .acquiring) {
                let total = ProcessTree.footprint(root: pid)
                var current = peak.load(ordering: .relaxed)
                while total > current {
                    let (exchanged, original) = peak.compareExchange(expected: current, desired: total, ordering: .relaxed)
                    if exchanged { break }
                    current = original
                }
                _ = wake.wait(timeout: .now() + .nanoseconds(Int(min(interval, 3600) * 1e9)))
            }
            done.signal()
        }
        thread.name = "xcslot.meter"
        thread.start()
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
