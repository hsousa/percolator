import Foundation
import Observation

/// The times of one place's notices (#1513): a progress notice shows only once it lasts, and an informational event
/// leaves after it has been drawn long enough to read.
@MainActor @Observable
public final class NoticeTimer {
    /// How long something under way by itself lasts before it is worth moving the content for.
    public static let progressDelay = Duration.seconds(1)
    /// How long an event that leaves by itself is drawn.
    public static let readingTime = Duration.seconds(20)

    private struct Reading: Hashable {
        let kind: NoticeKind
        let occurrence: String
    }

    /// The kinds that show, progress or not: one already showing keeps showing when it turns into progress.
    public private(set) var settled: Set<NoticeKind> = []

    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var waits: [NoticeKind: Task<Void, Never>] = [:]
    @ObservationIgnored private var readings: [Reading: Task<Void, Never>] = [:]

    public init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    isolated deinit { stop() }

    /// `notices` are the place's current ones, all of them.
    public func follow(_ notices: [Notice]) {
        let waiting = Set(notices.filter { $0.waitsToShow && !settled.contains($0.kind) }.map(\.kind))
        let now = Set(notices.map(\.kind)).subtracting(waiting)
        if settled != now { settled = now }
        for kind in waits.keys where !waiting.contains(kind) { waits.removeValue(forKey: kind)?.cancel() }
        for kind in waiting where waits[kind] == nil {
            waits[kind] = Task { [weak self, clock] in
                try? await clock.sleep(for: Self.progressDelay)
                guard !Task.isCancelled, let self else { return }
                waits[kind] = nil
                settled.insert(kind)
            }
        }
    }

    /// `drawn` are the notices on screen; `leave` dismisses one whose time is up.
    public func read(_ drawn: [Notice], leave: @escaping @MainActor (Notice) -> Void) {
        let leaving = Dictionary(
            drawn.filter(\.leavesByItself).map { (Reading(kind: $0.kind, occurrence: $0.occurrence), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for reading in readings.keys where leaving[reading] == nil { readings.removeValue(forKey: reading)?.cancel() }
        for (reading, notice) in leaving where readings[reading] == nil {
            readings[reading] = Task { [clock] in
                try? await clock.sleep(for: Self.readingTime)
                if !Task.isCancelled { leave(notice) }
            }
        }
    }

    /// The place left the screen: nothing is being read or waited for.
    public func stop() {
        waits.values.forEach { $0.cancel() }
        readings.values.forEach { $0.cancel() }
        waits = [:]
        readings = [:]
    }
}
