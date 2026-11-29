#if os(macOS)
import AppKit
#endif
import os
import PercolatorProtocol
import QuartzCore
import SwiftUI

/// Session switch latency (#626): the `session.switch` signpost interval runs from the sidebar click (`begin`) to the
/// commit of the frame in which a transcript made or retargeted (ADR 0016) since that click first shows rows
/// (`shown(since:)`).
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

    /// Runs a block on the main run loop's next pass, in every common mode. Tests replace it to run the block themselves:
    /// a suspended test lets other tests' commits in ahead of the run loop's blocks.
    var onNextPass: (@escaping @MainActor @Sendable () -> Void) -> Void = { work in
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { work() } }
    }

    /// Points inside a switch (#743), in the order a switch to an Agent tab reaches them.
    public enum Phase: String, CaseIterable, Sendable {
        /// The first body of the agent surface built for the switch.
        case surfaceBody = "surface.body"
        /// The transcript's AppKit host made (`makeNSView`), or a kept one shown the switch's agent (its retarget starts).
        case transcriptMake = "transcript.make"
        /// The transcript's first update with rows (since it was made or retargeted) starts.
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
    private var agent: AgentID?

    /// `agent`: what a kept view shows (ADR 0016); another one than at the last mark takes the switch open now, as a
    /// view built for it would.
    func mark(_ phase: SessionSwitchProbe.Phase, on probe: SessionSwitchProbe, shown agent: AgentID? = nil) {
        if agent != self.agent {
            self.agent = agent
            self.token = nil
        }
        let token = self.token ?? probe.generation
        self.token = token
        probe.mark(phase, since: token)
    }
}

/// One transcript's part in a switch (`TranscriptTableCoordinator`): made with the probe's generation, it ends that switch
/// once, after its first update with rows. A kept table shown another agent takes a new watch (#793): retargeted counts
/// as made.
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
    /// then ends it with that frame's commit (`endWithCommit(of:)`).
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

    #if os(macOS)
    /// Ends the switch with the Core Animation commit that draws this update of `view` (#785), whether the update runs
    /// inside that commit (the hosting view's `updateNSView`, in its layout phase) or before it. Called at the start of
    /// the update, before it queues its own run-loop blocks; `endAfterCommit` at its end.
    ///
    /// macOS has no commit handler, and a transaction's completion block runs after the run-loop blocks queued before
    /// the commit ended (the update's chrome refresh): a turn late for an update inside the commit. So `view` is marked
    /// for layout and display and a run-loop block looks at it on the next pass: both done means the commit that carried
    /// the update has just ended. Still marked, the commit is yet to come, and `endAfterCommit`'s completion block ends
    /// the switch right after it (the update's blocks have run by then).
    func endWithCommit(of view: NSView) {
        let watch = self
        view.needsLayout = true
        view.needsDisplay = true
        probe.onNextPass {
            if Self.isCommitted(view) { watch.end() }
        }
    }

    /// Laid out and drawn. A layout forced ahead of the commit clears only the first; a view with no layer (in no
    /// window) is never drawn.
    private static func isCommitted(_ view: NSView) -> Bool {
        !view.needsLayout && view.layer?.needsDisplay() == false
    }
    #endif

    /// Ends the switch once the update's Core Animation transaction is committed (macOS: if `endWithCommit`'s block
    /// hasn't; iOS: the only end, #796, UIKit commits the update's changes with that transaction). Called at the end of
    /// the update, inside the transaction its changes opened: a completion block set with none open waits for some
    /// later commit.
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
