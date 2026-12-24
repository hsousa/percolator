import Foundation

/// Whether one booted simulator keeps the host busy (#1573): at least half the cores for `startsAfter` without a break
/// starts an episode, `endsAfter` below that ends it. A sample covers the time since the previous one, so late samples on
/// a busy host count in full. Pure.
struct SimulatorHighCPUEpisode {
    static let startsAfter = Duration.seconds(120)
    static let endsAfter = Duration.seconds(30)

    /// Percent of one core, as `BootedSimulator.cpuPercent`.
    static func threshold(cores: Int) -> Double { Double(max(1, cores)) * 100 / 2 }

    /// Since when it is busy, only during an episode.
    private(set) var since: Date?
    private var busyFrom: (at: Duration, date: Date)?
    private var calmFrom: Duration?

    /// Takes in the `percent` used between `from` and `to`, `date` being the wall time at `to`. True when it starts an
    /// episode.
    mutating func observe(percent: Double, from: Duration, to: Duration, date: Date, cores: Int) -> Bool {
        guard percent >= Self.threshold(cores: cores) else {
            calm(from: from, to: to)
            return false
        }
        calmFrom = nil
        let start = busyFrom ?? (at: from, date: date - (to - from) / .seconds(1))
        busyFrom = start
        guard since == nil, to - start.at >= Self.startsAfter else { return false }
        since = start.date
        return true
    }

    /// Below the threshold between `from` and `to`, or not measured at all: only measured load counts as busy.
    mutating func calm(from: Duration, to: Duration) {
        busyFrom = nil
        let start = calmFrom ?? from
        calmFrom = start
        if to - start >= Self.endsAfter { since = nil }
    }
}
