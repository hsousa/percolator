import os
import PercolatorProtocol
import QuartzCore
import SwiftUI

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
    private var open: (state: OSSignpostIntervalState, phases: [Phase: OSSignpostIntervalState], began: ContinuousClock.Instant)?
    private let signposter: OSSignposter
    private let now: () -> ContinuousClock.Instant

    public init(signposter: OSSignposter = Perf.client, now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.signposter = signposter
        self.now = now
    }

    public var isOpen: Bool { open != nil }

    /// Points inside a switch (#743), in the order a switch to an Agent tab reaches them.
    public enum Phase: String, CaseIterable, Sendable {
        /// The first body of the agent surface built for the switch.
        case surfaceBody = "surface.body"
        /// The transcript's AppKit host made (`makeNSView`).
        case transcriptMake = "transcript.make"
        /// The transcript's first update with rows starts.
        case transcriptFill = "transcript.fill"

        /// The interval from the click to this phase, measured by the perf test like `session.switch`.
        var interval: StaticString {
            switch self {
            case .surfaceBody: Perf.Name.switchSurfaceBody
            case .transcriptMake: Perf.Name.switchTranscriptMake
            case .transcriptFill: Perf.Name.switchTranscriptFill
            }
        }
    }

    /// The phases the open switch (or the last ended one) reached, in order.
    public private(set) var marked: [Phase] = []

    /// A view made at `token` reached `phase`: ends that phase's interval (begun at the click), once per phase, only for
    /// the switch it was made for; true if marked. A phase never reached, like a dropped switch, stays unended.
    @discardableResult
    public func mark(_ phase: Phase, since token: UInt64) -> Bool {
        guard token == generation, let switching = open, !marked.contains(phase), let state = switching.phases[phase] else {
            return false
        }
        marked.append(phase)
        signposter.endInterval(phase.interval, state)
        return true
    }

    /// The person picked another session.
    public func begin() {
        generation += 1
        marked = []
        let id = signposter.makeSignpostID()
        let state = signposter.beginInterval(Perf.Name.sessionSwitch, id: id)
        var phases: [Phase: OSSignpostIntervalState] = [:]
        for phase in Phase.allCases {
            phases[phase] = signposter.beginInterval(phase.interval, id: id)
        }
        open = (state, phases, now())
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

/// A view's part in a switch, for a view that can't take the generation when made (a SwiftUI body, `@State`): it takes it
/// at its first mark, so a view built after the click marks that switch and one built before never does.
@MainActor
final class SessionSwitchMarker {
    private var token: UInt64?

    func mark(_ phase: SessionSwitchProbe.Phase, on probe: SessionSwitchProbe) {
        let token = self.token ?? probe.generation
        self.token = token
        probe.mark(phase, since: token)
    }
}

/// One transcript's part in a switch (`TranscriptTableCoordinator`): made with the probe's generation, it ends that switch
/// once, after its first update with rows.
@MainActor
struct SessionSwitchWatch {
    let probe: SessionSwitchProbe
    let token: UInt64
    private var done = false
    private var reached: Set<SessionSwitchProbe.Phase> = []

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

    /// Marks `phase` on the switch this transcript was made for; the probe is asked once per phase, so a long-lived table
    /// costs nothing per later update.
    mutating func mark(_ phase: SessionSwitchProbe.Phase) {
        guard reached.insert(phase).inserted else { return }
        probe.mark(phase, since: token)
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

/// A plain key rather than `@Entry`: the default is an optional main-actor class (see `TranscriptRowStateKey`).
private struct SessionSwitchProbeKey: EnvironmentKey {
    static var defaultValue: SessionSwitchProbe? { nil }
}

extension EnvironmentValues {
    /// The probe the agent surface and its transcript mark (nil: `SessionSwitchProbe.shared`); tests pass their own.
    var sessionSwitchProbe: SessionSwitchProbe? {
        get { self[SessionSwitchProbeKey.self] }
        set { self[SessionSwitchProbeKey.self] = newValue }
    }
}
