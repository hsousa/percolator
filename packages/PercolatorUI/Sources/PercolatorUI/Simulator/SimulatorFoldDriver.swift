import Foundation
import Observation

/// Runs `SimulatorFold.plan` (#292): `drawn` is what the surface draws, changed only through `perform` (the view wraps
/// each change in its animation: `duration` nil = none). Leading `set` steps apply at once (a first drawing never
/// waits); the rest run in order on the injected clock: an `animate` waits out its duration, an `animate` right after
/// a `set` waits one `frameGap` first (the panel the set inserts must be on screen before it can ease). A new target
/// cancels the run and plans again from `drawn` (the model value: where the running animation is headed).
/// `isRunning` (steps left) gates touches with the pose settle window.
@MainActor @Observable final class SimulatorFoldDriver {
    private(set) var drawn: SimulatorFold.Drawn?
    private(set) var isRunning = false
    /// One frame: a `set`'s insertion renders before the following `animate` starts.
    static let frameGap: Duration = .milliseconds(16)

    @ObservationIgnored private var goal: SimulatorFold.Drawn?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let perform: @MainActor (_ duration: TimeInterval?, _ change: () -> Void) -> Void

    init(clock: any Clock<Duration> = ContinuousClock(),
         perform: @escaping @MainActor (_ duration: TimeInterval?, _ change: () -> Void) -> Void) {
        self.clock = clock
        self.perform = perform
    }

    /// Heads for `target` (nil: no fold, clears the drawing); the same target again leaves a running plan alone.
    func update(to target: SimulatorFold.Drawn?, reduceMotion: Bool) {
        guard target != goal || (target == nil && drawn != nil) else { return }
        goal = target
        task?.cancel()
        task = nil
        guard let target else {
            perform(nil) { drawn = nil }
            isRunning = false
            return
        }
        var steps = SimulatorFold.plan(from: drawn, to: target, reduceMotion: reduceMotion)
        var setLast = false
        while case .set(let next)? = steps.first {
            perform(nil) { drawn = next }
            steps.removeFirst()
            setLast = true
        }
        guard !steps.isEmpty else {
            isRunning = false
            return
        }
        isRunning = true
        task = Task { [weak self, clock, steps, setLast] in
            var afterSet = setLast
            for step in steps {
                do {
                    switch step {
                    case .set(let next):
                        guard let self else { return }
                        perform(nil) { self.drawn = next }
                        afterSet = true
                    case .animate(let bend, let duration):
                        if afterSet { try await clock.sleep(for: Self.frameGap) }
                        guard let self, !Task.isCancelled else { return }
                        perform(duration) {
                            if let current = self.drawn { self.drawn = SimulatorFold.Drawn(screen: current.screen, bend: bend) }
                        }
                        afterSet = false
                        try await clock.sleep(for: .seconds(min(max(duration, 0), 10)))
                    }
                } catch {
                    return
                }
                if Task.isCancelled { return }
            }
            guard let self, !Task.isCancelled else { return }
            task = nil
            isRunning = false
        }
    }

    isolated deinit {
        task?.cancel()
    }
}
