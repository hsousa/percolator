import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The status bar's per-agent state (#794): one status bar is kept across agents, so a pick in flight and the usage
/// popover belong to the agent's `StatusBarState`, never to the view.
@MainActor @Suite(.timeLimit(.minutes(1))) struct StatusBarStateTests {
    @MainActor final class Gate {
        var picks: [AgentSettings] = []
        private let (released, release) = AsyncStream<Void>.makeStream()
        func pick(_ settings: AgentSettings) async {
            picks.append(settings)
            for await _ in released { break }
        }
        func finish() { release.yield() }
    }

    @Test func aPickIsPendingOnItsOwnAgentUntilItReturns() async {
        let (one, other) = (StatusBarState(), StatusBarState())
        let gate = Gate()
        one.run(.model, AgentSettings(model: "opus"), gate.pick)
        #expect(one.pending == .model)
        #expect(other.pending == nil, "another agent's bar is free")
        #expect(await waitUntil { gate.picks.count == 1 })
        #expect(one.pending == .model, "still in flight")
        gate.finish()
        #expect(await waitUntil { one.pending == nil })
        #expect(gate.picks == [AgentSettings(model: "opus")])
    }

    @Test func endingPresentationsClosesTheUsagePopover() {
        let state = StatusBarState()
        state.showsUsage = true
        state.endPresentations()
        #expect(!state.showsUsage)
    }

    @Test func eachAgentsSurfaceStateHasItsOwn() {
        #expect(AgentSurfaceState().statusBar !== AgentSurfaceState().statusBar)
    }
}
