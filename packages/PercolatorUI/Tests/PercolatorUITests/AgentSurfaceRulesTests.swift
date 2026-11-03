import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite struct AgentSurfaceRulesTests {
    @Test func aLiveAgentWithNoItemsShowsTheEmptyState() {
        #expect(AgentSurfaceRules.showsEmptyState(phase: .live, hasItems: false, isTurnActive: false, mode: .rendered))
    }

    @Test func itemsHideTheEmptyState() {
        #expect(!AgentSurfaceRules.showsEmptyState(phase: .live, hasItems: true, isTurnActive: false, mode: .rendered))
    }

    @Test func aRunningTurnHidesTheEmptyState() {
        #expect(!AgentSurfaceRules.showsEmptyState(phase: .live, hasItems: false, isTurnActive: true, mode: .rendered))
    }

    @Test func aTerminalHandOffHidesTheEmptyState() {
        #expect(!AgentSurfaceRules.showsEmptyState(phase: .live, hasItems: false, isTurnActive: false, mode: .terminal))
    }

    @Test(arguments: [AgentSession.Phase.loading, .reconnecting, .unavailable])
    func aSessionThatIsNotLiveShowsNoEmptyState(phase: AgentSession.Phase) {
        #expect(!AgentSurfaceRules.showsEmptyState(phase: phase, hasItems: false, isTurnActive: false, mode: .rendered))
    }

    @Test func theLimitBannerLinesUpWithThePendingRequestsAndTodoStrip() {
        #expect(LimitBanner.horizontalPadding == AgentSurfaceRules.blockInset)
        #expect(AgentSurfaceRules.blockInset == Spacing.xxl)
    }

    @Test func theForkRevisionFollowsTheRunningTurnAndForkHidesInATerminal() {
        #expect(AgentSurfaceRules.forkRevision(isTurnActive: false) != AgentSurfaceRules.forkRevision(isTurnActive: true))
        #expect(AgentSurfaceRules.offersFork(mode: .rendered, provider: nil))
        #expect(!AgentSurfaceRules.offersFork(mode: .terminal, provider: nil))
    }

    @Test func forkFollowsTheProviderCapability() {
        let noFork = ProviderInfo(id: ProviderID("codex"), displayName: "Codex", available: true, fork: false)
        let canFork = ProviderInfo(id: ProviderID("codex"), displayName: "Codex", available: true, fork: true)
        #expect(AgentSurfaceRules.offersFork(mode: .rendered, provider: nil))  // effective(nil) = Claude built-in, fork true
        #expect(AgentSurfaceRules.offersFork(mode: .rendered, provider: .claudeBuiltIn))
        #expect(!AgentSurfaceRules.offersFork(mode: .rendered, provider: noFork))
        #expect(AgentSurfaceRules.offersFork(mode: .rendered, provider: canFork))
        #expect(!AgentSurfaceRules.offersFork(mode: .terminal, provider: canFork))
    }
}
