import Foundation

/// How much row measuring a scroll may do (#629): each of the person's scroll ticks measures until `tickBudget` is
/// spent (the rest show at their estimates); once no tick has come for `idleDelay`, the idle work runs in budgeted
/// chunks, one per run-loop turn, until it is done; a tick in between sends it back to waiting. One task per burst of
/// ticks, not per tick. AppKit-free: the table supplies the work.
@MainActor final class TranscriptMeasurePacing {
    typealias Work = @MainActor (_ expired: @escaping () -> Bool) -> Bool

    /// Measuring one scroll tick may do: well inside a 120 Hz frame (8.3 ms) with the rest of the tick's work.
    static let tickBudget: Duration = .milliseconds(4)
    /// No scroll tick for this long = idle.
    static let idleDelay: Duration = .milliseconds(100)

    private let clock: any Clock<Duration>
    private var idle: Task<Void, Never>?
    /// Time since the last tick.
    private var sinceTick: () -> Duration = { .zero }
    /// Bumped per tick: idle work started before the latest tick stops between chunks.
    private var ticks = 0
    private var work: Work?

    /// Idle passes started (each runs its chunks to the end or a tick).
    private(set) var idlePasses = 0

    init(clock: any Clock<Duration> = ContinuousClock()) { self.clock = clock }

    /// A scroll tick happened and its idle work hasn't finished: measuring now goes by the budget.
    var isScrolling: Bool { idle != nil }

    /// A fresh budget: true once `tickBudget` has passed since this call.
    func budget() -> () -> Bool {
        let elapsed = clock.stopwatch()
        return { elapsed() >= Self.tickBudget }
    }

    /// A scroll tick: idle waits `idleDelay` from now. Then `chunk` runs with a fresh budget each time, until it returns
    /// false (nothing left); a later tick (whose `chunk` replaces this one) or `cancel` stops it.
    func scrolled(idleWork chunk: @escaping Work) {
        sinceTick = clock.stopwatch()
        ticks += 1
        work = chunk
        guard idle == nil else { return }
        idle = Task { [weak self] in await self?.runIdle() }
    }

    private func runIdle() async {
        while !Task.isCancelled {
            // Waits until a whole `idleDelay` has passed without a tick.
            while !Task.isCancelled {
                let remaining = Self.idleDelay - sinceTick()
                if remaining <= .zero { break }
                do { try await clock.sleep(for: remaining) } catch { return }
            }
            idlePasses += 1
            let started = ticks
            var done = false
            while !Task.isCancelled, ticks == started {
                guard let work, work(budget()) else {
                    done = true
                    break
                }
                await Self.nextRunLoopTurn()
            }
            if done && !Task.isCancelled && ticks == started {
                idle = nil
                work = nil
                return
            }
        }
    }

    /// Resumes on the main run loop's next pass, so events (the next scroll tick) go between chunks; a `Task.yield` on
    /// the main actor may run again in the same queue drain.
    private static func nextRunLoopTurn() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            RunLoop.main.perform(inModes: [.common]) { continuation.resume() }
        }
    }

    /// Stops waiting and any idle work (the table goes away).
    func cancel() {
        idle?.cancel()
        idle = nil
        work = nil
    }
}

private extension Clock where Duration == Swift.Duration {
    /// The time passed since this call.
    func stopwatch() -> () -> Swift.Duration {
        let start = now
        return { start.duration(to: self.now) }
    }
}
