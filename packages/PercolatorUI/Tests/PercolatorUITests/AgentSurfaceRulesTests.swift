import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct AgentSurfaceRulesTests {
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

    /// #718: the transcript, banners and request cards line up 16 pt in at compact width, 24 pt otherwise (the Mac
    /// reports no size class).
    @Test func theEmptyStateOnlyInvitesTypingWhereThereIsAField() {
        #expect(AgentEmptyState.message(hasField: true) == "Message the agent below to give it its first task.")
        #expect(AgentEmptyState.message(hasField: false) == "Give it its first task from Percolator on your Mac.")
    }

    @Test func contentIsInset16AtCompactWidthAnd24Otherwise() {
        #expect(AgentSurfaceRules.blockInset(.compact) == Spacing.xl)
        #expect(AgentSurfaceRules.blockInset(.regular) == Spacing.xxl)
        #expect(AgentSurfaceRules.blockInset(nil) == Spacing.xxl)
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

    static let block = ProviderBlock(provider: ProviderID("codex"), name: "Codex", reason: "codex not found")

    /// #235: a terminal hand-off decides first (it also hides Interrupt); otherwise an unavailable provider disables.
    @Test func theComposerIsDisabledByATerminalOrABlock() {
        #expect(AgentSurfaceRules.composerDisabled(mode: .rendered, block: nil) == nil)
        #expect(AgentSurfaceRules.composerDisabled(mode: .terminal, block: nil) == .terminal)
        #expect(AgentSurfaceRules.composerDisabled(mode: .rendered, block: Self.block) == .providerUnavailable)
        #expect(AgentSurfaceRules.composerDisabled(mode: .terminal, block: Self.block) == .terminal)
    }

    @Test func retryAndForkNeedTheProvider() {
        #expect(AgentSurfaceRules.canRetry(mode: .rendered, block: nil))
        #expect(!AgentSurfaceRules.canRetry(mode: .rendered, block: Self.block))
        #expect(!AgentSurfaceRules.canRetry(mode: .terminal, block: nil))
        #expect(AgentSurfaceRules.offersFork(mode: .rendered, provider: nil, block: nil))
        #expect(!AgentSurfaceRules.offersFork(mode: .rendered, provider: nil, block: Self.block))
    }

    /// New Session...'s prompt: the last top-level prompt; none sent yet -> empty.
    @Test func newSessionStartsFromTheLastPrompt() {
        var conversation = Conversation()
        #expect(AgentSurfaceRules.newSessionPrompt(in: conversation) == "")
        conversation.apply(.userMessage(UserMessage(id: "u", text: "fix the build", parentToolUseID: nil)))
        conversation.apply(.userMessage(UserMessage(id: "v", text: "and the tests", parentToolUseID: nil)))
        #expect(AgentSurfaceRules.newSessionPrompt(in: conversation) == "and the tests")
    }

    @MainActor @Test func theBannerNamesTheProviderAndTheReason() {
        #expect(ProviderUnavailableBanner.message(for: Self.block) == "Codex isn't available: codex not found")
    }

    /// #457: the line under the headline says what this conversation can do; a CLI not found shows where it was looked for.
    @Test func theBannerNoteFollowsTheSwitchOffer() {
        let codex = ProviderInfo(id: .codex, displayName: "Codex", available: true)
        #expect(ProviderBannerText.note(for: Self.block, offer: .inPlace([codex])) == "Nothing has been sent yet, so you can switch provider.")
        #expect(ProviderBannerText.note(for: Self.block, offer: .locked)
            == "This conversation can't move to another provider. Its transcript stays readable.")
        #expect(ProviderBannerText.note(for: Self.block, offer: .none)
            == "This conversation can't continue here until Codex runs. Its transcript stays readable.")
        #expect(ProviderBannerText.switchTitle(codex) == "Switch to Codex")
        #expect(ProviderBannerText.help(for: Self.block) == nil)
        var notFound = Self.block
        notFound.searchedPath = "~/bin, /usr/bin"
        #expect(ProviderBannerText.help(for: notFound) == "Searched: ~/bin, /usr/bin")
    }
}
