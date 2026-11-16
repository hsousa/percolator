import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// A host's build queue rows for the footer (#746; one per `HostScope`, shared by every window): the live snapshot's
/// jobs plus each job that just finished, kept for `duration` with how it ended so it doesn't vanish (and its popover
/// with it). Which jobs left is `SlotFinishes`: a running one lingers at once; a waiting one was usually cancelled, but
/// may have run and finished between two pushes, so it lingers only once its timeline shows it started and ended. The
/// first snapshot, and the first after the queue stops being live, is a baseline (a disconnect empties the queue; that
/// is not "everything finished"); going offline drops what lingers. A job whose popover is open (`retain`, counted per
/// window) stays past its time until the last `release`. Exits come from `runs` (`slots.timelines`): asked once per
/// batch, again `exitRetry` later while a run isn't ended or listed yet (the writer may still be closing it), at most
/// `exitAttempts` times; an exit never found stays `.pending`, a vanished waiting job never found is dropped.
@MainActor @Observable
public final class SlotQueueLinger {
    public static let duration: Duration = .seconds(30)
    public static let exitRetry: Duration = .seconds(2)
    public static let exitAttempts = 3

    private struct Lingering {
        var job: SlotJob
        var finish: SlotQueueEntry.Finish
        var finishedAt: Date
    }

    public private(set) var entries: [SlotQueueEntry] = []
    /// Lingering jobs past their time, kept only because a popover holds them (tests read it).
    @ObservationIgnored private(set) var expired: Set<String> = []

    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let runs: @MainActor () async -> [SlotTimelineSummary]?
    /// The last live snapshot's jobs; nil = no baseline yet.
    @ObservationIgnored private var previous: [SlotJob]?
    /// In finish order.
    @ObservationIgnored private var lingering: [Lingering] = []
    /// Waiting jobs that left, by id, with when they did: shown only if their timeline says they ran.
    @ObservationIgnored private var candidates: [String: Lingering] = [:]
    @ObservationIgnored private var timers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var lookup: Task<Void, Never>?
    @ObservationIgnored private var lookupAgain = false
    @ObservationIgnored private var holds: [String: Int] = [:]
    @ObservationIgnored private var slotsTask: Task<Void, Never>?

    public init(
        clock: any Clock<Duration> = ContinuousClock(), now: @escaping () -> Date = Date.init,
        runs: @escaping @MainActor () async -> [SlotTimelineSummary]?
    ) {
        self.clock = clock
        self.now = now
        self.runs = runs
    }

    /// Follows `slots` until `stop()`: every push and every live change is an `update`.
    public func observe(slots: SlotQueue) {
        guard slotsTask == nil else { return }
        // Weak: a queue (or scope) dropped without `stop()` must not be kept alive by this loop.
        let states = Observations { [weak slots] in slots.map { ($0.snapshot, $0.isLive) } }
        slotsTask = Task { [weak self] in
            for await state in states {
                guard let self, let (snapshot, isLive) = state else { return }
                self.update(snapshot, isLive: isLive)
            }
        }
    }

    /// Following a queue (between `observe(slots:)` and `stop`).
    public var isObservingSlots: Bool { slotsTask != nil }

    /// Takes the queue's current state.
    public func update(_ snapshot: SlotSnapshot, isLive: Bool) {
        guard isLive else { return reset() }
        let ids = Set(snapshot.jobs.map(\.id))
        // A job back in the snapshot is live again (never expected: ids aren't reused).
        for id in lingering.map(\.job.id) where ids.contains(id) { drop(id) }
        if let previous {
            let (ran, left) = SlotFinishes.vanished(previous: previous, current: snapshot.jobs)
            let at = now()
            for job in ran where !isLingering(job.id) {
                lingering.append(Lingering(job: job, finish: .pending, finishedAt: at))
                startTimer(job.id)
            }
            for job in left { candidates[job.id] = Lingering(job: job, finish: .pending, finishedAt: at) }
            if !ran.isEmpty || !left.isEmpty { lookUpExits() }
        }
        previous = snapshot.jobs
        rebuild()
    }

    /// A window shows `id`'s popover: its row stays past its time until the last `release`.
    public func retain(_ id: String) {
        holds[id, default: 0] += 1
    }

    /// A window's popover on `id` closed (or its list went away); a job never retained changes nothing.
    public func release(_ id: String) {
        guard let count = holds[id] else { return }
        if count > 1 {
            holds[id] = count - 1
            return
        }
        holds[id] = nil
        if expired.contains(id) { drop(id) }
    }

    /// For good: stops following, cancels the timers and the lookup and forgets everything.
    public func stop() {
        slotsTask?.cancel()
        slotsTask = nil
        reset()
    }

    private func reset() {
        for timer in timers.values { timer.cancel() }
        timers = [:]
        lookup?.cancel()
        lookup = nil
        lookupAgain = false
        lingering = []
        candidates = [:]
        expired = []
        previous = nil
        rebuild()
    }

    private func isLingering(_ id: String) -> Bool { lingering.contains { $0.job.id == id } }

    private func drop(_ id: String) {
        timers.removeValue(forKey: id)?.cancel()
        expired.remove(id)
        lingering.removeAll { $0.job.id == id }
        rebuild()
    }

    private func startTimer(_ id: String) {
        let clock = clock, duration = Self.duration
        timers[id] = Task { [weak self] in
            do { try await clock.sleep(for: duration) } catch { return }
            self?.expire(id)
        }
    }

    private func expire(_ id: String) {
        timers[id] = nil
        guard isLingering(id) else { return }
        if holds[id] != nil { expired.insert(id) } else { drop(id) }
    }

    /// One lookup at a time; finishes while it runs make it go round again with fresh attempts.
    private func lookUpExits() {
        guard lookup == nil else {
            lookupAgain = true
            return
        }
        let runs = runs, clock = clock, retry = Self.exitRetry
        lookup = Task { [weak self] in
            var attempt = 0
            while true {
                let list = await runs()
                // Cancelled by a reset while asking: this answer belongs to a queue that's gone, and `lookup` may be
                // the next lookup already.
                if Task.isCancelled { return }
                guard self?.apply(list, attempt: &attempt) == true else { return }
                do { try await clock.sleep(for: retry) } catch { return }
            }
        }
    }

    /// Fills in what `list` knows; true = ask again after `exitRetry`.
    private func apply(_ list: [SlotTimelineSummary]?, attempt: inout Int) -> Bool {
        if let list {
            let byID = Dictionary(list.map { ($0.jobID, $0) }, uniquingKeysWith: { first, _ in first })
            for index in lingering.indices where lingering[index].finish == .pending {
                if let run = byID[lingering[index].job.id], run.ended { lingering[index].finish = .exit(run.exit) }
            }
            for (id, candidate) in candidates {
                guard let run = byID[id], run.ended else { continue }
                candidates[id] = nil
                // Never admitted: cancelled while waiting.
                guard run.startedAt != nil, !isLingering(id) else { continue }
                lingering.append(Lingering(job: candidate.job, finish: .exit(run.exit), finishedAt: candidate.finishedAt))
                startTimer(id)
            }
            rebuild()
        }
        attempt += 1
        if lookupAgain {
            lookupAgain = false
            attempt = 0
        }
        let open = !candidates.isEmpty || lingering.contains { $0.finish == .pending }
        guard open, attempt < Self.exitAttempts else {
            candidates = [:]
            lookup = nil
            return false
        }
        return true
    }

    /// Live jobs in the daemon's order, each pool's lingering jobs (in finish order) ahead of its first live job; a
    /// pool with none live puts them last.
    private func rebuild() {
        var rows: [SlotQueueEntry] = []
        var placed = Set<String>()
        for job in previous ?? [] {
            if !placed.contains(job.pool) {
                placed.insert(job.pool)
                rows += lingering.filter { $0.job.pool == job.pool }.map(Self.entry)
            }
            rows.append(SlotQueueEntry(job: job))
        }
        rows += lingering.filter { !placed.contains($0.job.pool) }.map(Self.entry)
        if rows != entries { entries = rows }
    }

    private static func entry(_ lingering: Lingering) -> SlotQueueEntry {
        SlotQueueEntry(job: lingering.job, finish: lingering.finish, finishedAt: lingering.finishedAt)
    }
}
