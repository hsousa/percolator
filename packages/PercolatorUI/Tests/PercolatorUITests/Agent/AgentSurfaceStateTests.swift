import Observation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The per-agent surface state object (ADR 0016, #791).
@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSurfaceStateTests {
    /// Whether `change` invalidates an observer of `read`.
    private func invalidates(_ state: AgentSurfaceState, reading read: (AgentSurfaceState) -> Void, change: () -> Void) -> Bool {
        nonisolated(unsafe) var fired = false
        withObservationTracking { read(state) } onChange: { fired = true }
        change()
        return fired
    }

    /// Where a test's composer text lives: no draft, writes dropped.
    private static let target = ComposerModel.Target(draft: nil, initialText: "", write: { _ in })

    private func text(_ state: AgentSurfaceState) -> String { state.composer.text(in: Self.target) }

    @Test func aNewStateAsksForNothing() {
        let state = AgentSurfaceState()
        #expect(state.followRequest == 0)
        #expect(state.jumpRequest == 0)
        #expect(text(state) == "")
    }

    @Test func followAndJumpBumpOnlyTheirOwnRequest() {
        let state = AgentSurfaceState()
        state.follow()
        state.follow()
        #expect(state.followRequest == 2)
        #expect(state.jumpRequest == 0)
        state.jump()
        #expect(state.followRequest == 2)
        #expect(state.jumpRequest == 1)
    }

    @Test func aTakeAnsweredWithNothingChangesNothing() {
        let state = AgentSurfaceState()
        #expect(state.insert(taking: nil, in: Self.target) == false)
        #expect(text(state) == "")
        #expect(state.insert(taking: QueueTaken(text: "kept"), in: Self.target))
        #expect(state.insert(taking: nil, in: Self.target) == false)
        #expect(text(state) == "kept")
    }

    /// #792: a take is applied to the agent's composer model at once, composer shown or not, so it is never lost and
    /// the same text taken twice lands twice.
    @Test func eachTakeLandsInTheComposerModelOnce() {
        let state = AgentSurfaceState()
        #expect(state.insert(taking: QueueTaken(text: "second"), in: Self.target))
        #expect(text(state) == "second")
        #expect(state.insert(taking: QueueTaken(text: "second"), in: Self.target))
        #expect(text(state) == "second\n\nsecond")
    }

    /// The transcript reads the requests: a composer change must not re-run it, nor a request the composer's readers.
    @Test func aChangeInvalidatesOnlyItsOwnReaders() {
        let state = AgentSurfaceState()
        #expect(invalidates(state, reading: { _ = $0.followRequest }, change: { state.follow() }))
        #expect(invalidates(state, reading: { _ = $0.jumpRequest }, change: { state.jump() }))
        #expect(invalidates(state, reading: { _ = self.text($0) }, change: { state.insert(taking: QueueTaken(text: "x"), in: Self.target) }))
        #expect(!invalidates(state, reading: { _ = self.text($0) }, change: { state.follow(); state.jump() }))
        #expect(!invalidates(state, reading: { _ = $0.followRequest }, change: { state.jump(); state.insert(taking: QueueTaken(text: "y"), in: Self.target) }))
        #expect(!invalidates(state, reading: { _ = $0.jumpRequest }, change: { state.follow() }))
    }

    /// Two agents' states (or two windows' for one agent) share nothing.
    @Test func statesAreIndependent() {
        let (one, other) = (AgentSurfaceState(), AgentSurfaceState())
        one.follow()
        one.jump()
        one.insert(taking: QueueTaken(text: "x"), in: Self.target)
        #expect(other.followRequest == 0)
        #expect(other.jumpRequest == 0)
        #expect(text(other) == "")
        #expect(one.composer !== other.composer)
    }
}
