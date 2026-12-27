import Foundation
import PercolatorProtocol
import Synchronization

/// Why a background refresh runs: `events` alone (the program is told them, `event.on`, #1649), or anything else (its timer, a
/// watched path) with or without them.
enum PanelRefreshCause: Sendable, Equatable {
    case events(Set<PanelRefreshSpec.Event>)
    case other

    /// One run for both.
    func merged(with cause: PanelRefreshCause?) -> PanelRefreshCause {
        switch (self, cause) {
        case (_, nil): self
        case (.events(let mine), .events(let theirs)?): .events(mine.union(theirs))
        default: .other
        }
    }
}

/// Times panel tabs' background refreshes (#1418, ADR 0050) on an injected clock (tests: `ManualClock`). It only says
/// when: `fire` asks `PanelService` for a run, which tells it back with `ran` once that run is over (any outcome).
///
/// - Timer: a tab with an interval reruns that long after its last run. Shown (or `always`): the interval. Hidden
///   (`backoff`): the interval, then each gap doubles up to `maxHiddenGap`. `paused`, or no interval: no timer.
/// - Triggers (a watched file, a session event): coalesced over `coalesce`. Hidden `backoff` tabs only go stale; `paused`
///   ignores them.
/// - Showing a tab: its gap is back to the interval; it fires at once when stale or its last run is an interval old,
///   else its timer is re-armed for what is left of the interval.
final class PanelRefreshScheduler: Sendable {
    /// The longest gap a hidden tab's backoff reaches (an interval longer than this is kept as is).
    static let maxHiddenGap: Duration = .seconds(30 * 60)
    /// Triggers closer together than this make one run.
    static let defaultCoalesce: Duration = .seconds(1)

    /// How a tab refreshes: its panel's interval (nil = no timer) and the mode in force (host override, else manifest).
    struct Plan: Sendable, Equatable {
        var every: Duration?
        var mode: PanelRefreshMode

        static let none = Plan(every: nil, mode: .paused)
    }

    typealias Fire = @Sendable (PanelTabID, PanelRefreshCause) async -> Void

    private struct Tab {
        var plan: Plan = .none
        /// Timer gaps taken in a row while hidden: the next is `every * 2^hiddenRuns`.
        var hiddenRuns = 0
        var sinceRun: (@Sendable () -> Duration)?
        /// A trigger arrived while hidden in `backoff`: showing the tab reruns it.
        var stale = false
        var timer: Task<Void, Never>?
        var timerGeneration = 0
        var pending: Task<Void, Never>?
        /// Why the pending run or the stale tab's next one is wanted.
        var cause: PanelRefreshCause?
        /// The gap the armed timer waits (tests).
        var armedGap: Duration?
    }

    private struct State {
        var tabs: [PanelTabID: Tab] = [:]
        var visible: Set<PanelTabID> = []
        var stopped = false
        var fire: Fire?
    }

    private let state = Mutex(State())
    private let clock: any Clock<Duration>
    private let coalesce: Duration

    init(clock: any Clock<Duration>, coalesce: Duration = PanelRefreshScheduler.defaultCoalesce) {
        self.clock = clock
        self.coalesce = coalesce
    }

    /// Where runs are asked for; set once by the owner.
    func onFire(_ fire: @escaping Fire) {
        state.withLock { $0.fire = fire }
    }

    /// The tab's run is over: its timer starts from now under `plan`. A trigger that came during the run stays.
    /// `keepsInterval` (a run for `workItems` alone, #1649: the program may have fetched nothing): the interval still counts from
    /// the run before, so such runs never hold it off.
    func ran(_ id: PanelTabID, plan: Plan, keepsInterval: Bool = false) {
        state.withLock { state in
            guard !state.stopped else { return }
            var tab = state.tabs[id] ?? Tab()
            if keepsInterval, tab.plan == plan, let sinceRun = tab.sinceRun {
                guard tab.timer == nil else { return }
                let gap = nextGap(&tab, visible: state.visible.contains(id))
                let elapsed = sinceRun()
                arm(&tab, id: id, after: gap.map { max($0 - elapsed, .zero) }, fire: state.fire)
                state.tabs[id] = tab
                return
            }
            tab.plan = plan
            tab.sinceRun = clock.stopwatch()
            let gap = nextGap(&tab, visible: state.visible.contains(id))
            arm(&tab, id: id, after: gap, fire: state.fire)
            state.tabs[id] = tab
        }
    }

    /// The tab's first run read its `plan` (#1499): triggers count from now on, before `ran` (one during the run keeps a
    /// hidden `backoff` tab stale, else fires and waits for the run). A tab already known keeps its plan until `ran`.
    func planned(_ id: PanelTabID, plan: Plan) {
        state.withLock { state in
            guard !state.stopped, state.tabs[id] == nil else { return }
            state.tabs[id] = Tab(plan: plan)
        }
    }

    /// The tab's mode changed (a host override set or cleared) without a run: its backoff starts over and its timer counts
    /// from its last run under `plan` (due already: fires at once).
    func replan(_ id: PanelTabID, plan: Plan) {
        state.withLock { state in
            guard !state.stopped, var tab = state.tabs[id], tab.plan != plan else { return }
            tab.plan = plan
            tab.hiddenRuns = 0
            if plan.mode == .paused { tab.stale = false }
            let gap = nextGap(&tab, visible: state.visible.contains(id))
            let elapsed = tab.sinceRun?() ?? .zero
            arm(&tab, id: id, after: gap.map { max($0 - elapsed, .zero) }, fire: state.fire)
            state.tabs[id] = tab
        }
    }

    /// A run of the tab begins: it covers every trigger before it (a trigger during it keeps the tab stale).
    func started(_ id: PanelTabID) {
        state.withLock { state in
            state.tabs[id]?.stale = false
            if state.tabs[id]?.pending == nil { state.tabs[id]?.cause = nil }
        }
    }

    /// A watched file changed or a session event the panel listens to happened.
    func trigger(_ id: PanelTabID, cause: PanelRefreshCause = .other) {
        state.withLock { state in
            guard !state.stopped, var tab = state.tabs[id] else { return }
            switch tab.plan.mode {
            case .paused: return
            case .backoff where !state.visible.contains(id):
                tab.stale = true
                tab.cause = cause.merged(with: tab.cause)
            case .backoff, .always:
                guard let fire = state.fire else { return }
                tab.cause = cause.merged(with: tab.cause)
                guard tab.pending == nil else { break }
                let coalesce = coalesce
                tab.pending = Task { [clock, weak self] in
                    do { try await clock.sleep(for: coalesce) } catch { return }
                    guard let cause = self?.claimPending(id) else { return }
                    await fire(id, cause)
                }
            }
            state.tabs[id] = tab
        }
    }

    /// The tabs some client shows now (replaces the last set).
    func setVisible(_ ids: Set<PanelTabID>) {
        var due: [(PanelTabID, PanelRefreshCause)] = []
        let fire = state.withLock { state -> Fire? in
            guard !state.stopped else { return nil }
            let shown = ids.subtracting(state.visible)
            state.visible = ids
            for id in shown {
                guard var tab = state.tabs[id], tab.plan.mode != .paused else { continue }
                tab.hiddenRuns = 0
                let elapsed = tab.sinceRun?() ?? .zero
                let isOld = tab.plan.every.map { elapsed >= $0 } ?? false
                if tab.stale || isOld {
                    due.append((id, isOld ? .other : tab.cause ?? .other))
                    tab.stale = false
                    if tab.pending == nil { tab.cause = nil }
                    cancelTimer(&tab)
                } else if let every = tab.plan.every {
                    arm(&tab, id: id, after: every - elapsed, fire: state.fire)
                }
                state.tabs[id] = tab
            }
            return state.fire
        }
        guard let fire, !due.isEmpty else { return }
        Task { for (id, cause) in due { await fire(id, cause) } }
    }

    /// The tab is gone: its timer and pending trigger stop.
    func forget(_ id: PanelTabID) {
        state.withLock { state in
            guard var tab = state.tabs.removeValue(forKey: id) else { return }
            cancelTimer(&tab)
            tab.pending?.cancel()
        }
    }

    /// Stops every timer and refuses new ones (daemon stop).
    func stop() {
        state.withLock { state in
            state.stopped = true
            for var tab in state.tabs.values {
                cancelTimer(&tab)
                tab.pending?.cancel()
            }
            state.tabs.removeAll()
        }
    }

    /// The gap the tab's armed timer waits, nil without one (tests).
    func armedGap(_ id: PanelTabID) -> Duration? { state.withLock { $0.tabs[id]?.armedGap } }

    /// Whether a hidden tab missed a trigger (tests).
    func isStale(_ id: PanelTabID) -> Bool { state.withLock { $0.tabs[id]?.stale ?? false } }

    // MARK: - Private

    /// The gap before the next timer run, advancing the backoff of a hidden tab.
    private func nextGap(_ tab: inout Tab, visible: Bool) -> Duration? {
        guard let every = tab.plan.every, tab.plan.mode != .paused else { return nil }
        guard !visible, tab.plan.mode == .backoff else {
            tab.hiddenRuns = 0
            return every
        }
        let ceiling = max(every, Self.maxHiddenGap)
        var gap = every
        for _ in 0..<tab.hiddenRuns where gap < ceiling { gap *= 2 }
        tab.hiddenRuns += 1
        return min(gap, ceiling)
    }

    private func arm(_ tab: inout Tab, id: PanelTabID, after gap: Duration?, fire: Fire?) {
        cancelTimer(&tab)
        guard let gap, let fire else { return }
        tab.timerGeneration += 1
        tab.armedGap = gap
        let generation = tab.timerGeneration
        tab.timer = Task { [clock, weak self] in
            do { try await clock.sleep(for: gap) } catch { return }
            guard self?.claimTimer(id, generation) == true else { return }
            await fire(id, .other)
        }
    }

    private func cancelTimer(_ tab: inout Tab) {
        tab.timer?.cancel()
        tab.timer = nil
        tab.armedGap = nil
    }

    /// True when the timer is still the tab's latest; it then no longer counts as armed.
    private func claimTimer(_ id: PanelTabID, _ generation: Int) -> Bool {
        state.withLock { state in
            guard !state.stopped, state.tabs[id]?.timerGeneration == generation else { return false }
            state.tabs[id]?.timer = nil
            state.tabs[id]?.armedGap = nil
            return true
        }
    }

    /// Why the pending run is wanted, which is then no longer pending; nil when it isn't.
    private func claimPending(_ id: PanelTabID) -> PanelRefreshCause? {
        state.withLock { state in
            guard !state.stopped, state.tabs[id]?.pending != nil else { return nil }
            let cause = state.tabs[id]?.cause ?? .other
            state.tabs[id]?.pending = nil
            state.tabs[id]?.cause = nil
            return cause
        }
    }
}
