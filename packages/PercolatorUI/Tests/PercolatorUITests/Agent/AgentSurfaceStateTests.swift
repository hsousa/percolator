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

    @Test func aNewStateAsksForNothing() {
        let state = AgentSurfaceState()
        #expect(state.followRequest == 0)
        #expect(state.jumpRequest == 0)
        #expect(state.composerInsertion == nil)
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

    @Test func aTakeAnsweredWithNothingKeepsTheInsertion() {
        let state = AgentSurfaceState()
        #expect(state.insert(taking: nil) == false)
        #expect(state.composerInsertion == nil)
        #expect(state.insert(taking: QueueTaken(text: "kept")))
        #expect(state.insert(taking: nil) == false)
        #expect(state.composerInsertion == ComposerInsertion(serial: 1, text: "kept"))
    }

    @Test func eachTakeFollowsThePreviousSoTheSameTextAppliesTwice() {
        let state = AgentSurfaceState()
        #expect(state.insert(taking: QueueTaken(text: "second")))
        #expect(state.composerInsertion == ComposerInsertion(serial: 1, text: "second"))
        #expect(state.insert(taking: QueueTaken(text: "second")))
        #expect(state.composerInsertion == ComposerInsertion(serial: 2, text: "second"))
    }

    /// The transcript reads the requests, the surface body the insertion: one must not re-run the other's reader.
    @Test func aChangeInvalidatesOnlyItsOwnReaders() {
        let state = AgentSurfaceState()
        #expect(invalidates(state, reading: { _ = $0.followRequest }, change: { state.follow() }))
        #expect(invalidates(state, reading: { _ = $0.jumpRequest }, change: { state.jump() }))
        #expect(invalidates(state, reading: { _ = $0.composerInsertion }, change: { state.insert(taking: QueueTaken(text: "x")) }))
        #expect(!invalidates(state, reading: { _ = $0.composerInsertion }, change: { state.follow(); state.jump() }))
        #expect(!invalidates(state, reading: { _ = $0.followRequest }, change: { state.jump(); state.insert(taking: QueueTaken(text: "y")) }))
        #expect(!invalidates(state, reading: { _ = $0.jumpRequest }, change: { state.follow() }))
    }

    /// Two agents' states (or two windows' for one agent) share nothing.
    @Test func statesAreIndependent() {
        let (one, other) = (AgentSurfaceState(), AgentSurfaceState())
        one.follow()
        one.jump()
        one.insert(taking: QueueTaken(text: "x"))
        #expect(other.followRequest == 0)
        #expect(other.jumpRequest == 0)
        #expect(other.composerInsertion == nil)
    }
}
