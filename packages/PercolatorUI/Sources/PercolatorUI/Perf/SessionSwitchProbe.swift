import os
import PercolatorProtocol
import QuartzCore

/// Session switch latency (#626): the `session.switch` signpost interval runs from the sidebar click (`begin`) to the
/// commit of the frame in which a transcript made since that click first shows rows (`shown(since:)`).
///
/// Only switches that end within `maxDuration` are counted: one that doesn't (the session shows a terminal tab or the
/// empty state, and a transcript only appears later, after a tab click or the first prompt) is dropped, its interval left
/// unended so it never reaches a measurement. One switch is open at a time: a newer click drops the older one the same way.
/// The probe is app-wide: a transcript another window makes within the limit can end a switch (rare; measurement runs
/// use one window).
@MainActor
public final class SessionSwitchProbe {
    public static let shared = SessionSwitchProbe()
    /// Longer than any real switch, shorter than a person's tab click or first prompt.
    public static let maxDuration: Duration = .seconds(5)

    /// Bumped by each `begin`; a transcript takes it when made and may end only the switch that carries it.
    public private(set) var generation: UInt64 = 0
    private var open: (state: OSSignpostIntervalState, began: ContinuousClock.Instant)?
    private let signposter: OSSignposter
    private let now: () -> ContinuousClock.Instant

    public init(signposter: OSSignposter = Perf.client, now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.signposter = signposter
        self.now = now
    }

    public var isOpen: Bool { open != nil }

    /// The person picked another session.
    public func begin() {
        generation += 1
        open = (signposter.beginInterval(Perf.Name.sessionSwitch, id: signposter.makeSignpostID()), now())
    }

    /// A transcript made at `token` (the `generation` then) drew its rows. Ends the open switch when the transcript was made
    /// for it and within `maxDuration`, else drops it; true if it ended one.
    @discardableResult
    public func shown(since token: UInt64) -> Bool {
        guard token == generation, let switching = open else { return false }
        open = nil
        guard now() - switching.began <= Self.maxDuration else { return false }
        signposter.endInterval(Perf.Name.sessionSwitch, switching.state)
        return true
    }
}

/// One transcript's part in a switch (`TranscriptTableCoordinator`): made with the probe's generation, it ends that switch
/// once, after its first update with rows.
@MainActor
struct SessionSwitchWatch {
    let probe: SessionSwitchProbe
    let token: UInt64
    private var done = false

    init(probe: SessionSwitchProbe) {
        self.probe = probe
        token = probe.generation
    }

    /// True once: the first update with rows while the switch this transcript was made for is still open. The caller
    /// then calls `end()` once that frame is committed.
    mutating func firstRows(_ hasRows: Bool) -> Bool {
        guard !done, hasRows else { return false }
        done = true
        return probe.isOpen && probe.generation == token
    }

    func end() { probe.shown(since: token) }

    /// Ends the switch once the current Core Animation transaction, the one carrying this update's frame, is committed.
    func endAfterCommit() {
        let watch = self
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { watch.end() } }
        CATransaction.commit()
    }
}
