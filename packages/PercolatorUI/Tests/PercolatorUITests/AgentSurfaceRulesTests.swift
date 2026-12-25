import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct AgentSurfaceRulesTests {
    /// #1105: only a composer with nothing stacked above it meets the transcript (no top padding); any banner keeps it.
    @Test func anyBannerAboveTheComposerKeepsItFromMeetingTheTranscript() {
        func meets(limit: Bool = false, model: Bool = false, start: Bool = false, block: Bool = false, landing: Bool = false) -> Bool {
            AgentSurfaceRules.composerMeetsTranscript(hasLimit: limit, hasModelProblem: model, hasStartError: start, hasProviderBlock: block, hasLanding: landing)
        }
        #expect(meets())
        #expect(!meets(limit: true) && !meets(model: true) && !meets(start: true) && !meets(block: true) && !meets(landing: true))
    }

    @Test func aLiveAgentWithNoItemsShowsTheEmptyState() {
        #expect(AgentSurfaceRules.showsEmptyState(phase: .live, hasItems: false, isTurnActive: false))
    }

    @Test func itemsHideTheEmptyState() {
        #expect(!AgentSurfaceRules.showsEmptyState(phase: .live, hasItems: true, isTurnActive: false))
    }

    @Test func aRunningTurnHidesTheEmptyState() {
        #expect(!AgentSurfaceRules.showsEmptyState(phase: .live, hasItems: false, isTurnActive: true))
    }

    /// A question to the person is the transcript's last row (#1592): an agent never spoken to must still show it.
    @Test func aQuestionToThePersonHidesTheEmptyState() {
        #expect(!AgentSurfaceRules.showsEmptyState(phase: .live, hasItems: false, isTurnActive: false, hasAsk: true))
    }

    @Test(arguments: [AgentSession.Phase.loading, .reconnecting, .unavailable])
    func aSessionThatIsNotLiveShowsNoEmptyState(phase: AgentSession.Phase) {
        #expect(!AgentSurfaceRules.showsEmptyState(phase: phase, hasItems: false, isTurnActive: false))
    }

    /// #718: the transcript, banners and request cards line up 16 pt in at compact width, 24 pt otherwise (the Mac
    /// reports no size class).
    @MainActor @Test func theEmptyStateOnlyInvitesTypingWhereThereIsAField() {
        #expect(AgentEmptyState.message(hasField: true) == "Message the agent below to give it its first task.")
        #expect(AgentEmptyState.message(hasField: false) == "Give it its first task from Percolator on your Mac.")
    }

    @Test func contentIsInset16AtCompactWidthAnd24Otherwise() {
        #expect(AgentSurfaceRules.blockInset(.compact) == Spacing.xl)
        #expect(AgentSurfaceRules.blockInset(.regular) == Spacing.xxl)
        #expect(AgentSurfaceRules.blockInset(nil) == Spacing.xxl)
    }

    @Test func theForkRevisionFollowsTheRunningTurn() {
        #expect(AgentSurfaceRules.forkRevision(isTurnActive: false) != AgentSurfaceRules.forkRevision(isTurnActive: true))
    }

    @Test func forkFollowsTheProviderCapability() {
        let noFork = ProviderInfo(id: ProviderID("codex"), displayName: "Codex", available: true, fork: false)
        let canFork = ProviderInfo(id: ProviderID("codex"), displayName: "Codex", available: true, fork: true)
        #expect(AgentSurfaceRules.offersFork(provider: nil))  // effective(nil) = Claude built-in, fork true
        #expect(AgentSurfaceRules.offersFork(provider: .claudeBuiltIn))
        #expect(!AgentSurfaceRules.offersFork(provider: noFork))
        #expect(AgentSurfaceRules.offersFork(provider: canFork))
    }

    static let block = ProviderBlock(provider: ProviderID("codex"), name: "Codex", reason: "codex not found")

    /// #235: an unavailable provider disables the composer.
    @Test func theComposerIsDisabledByABlock() {
        #expect(AgentSurfaceRules.composerDisabled(block: nil) == nil)
        #expect(AgentSurfaceRules.composerDisabled(block: Self.block) == .providerUnavailable)
    }

    @Test func forkNeedsTheProvider() {
        #expect(AgentSurfaceRules.offersFork(provider: nil, block: nil))
        #expect(!AgentSurfaceRules.offersFork(provider: nil, block: Self.block))
    }

    /// New Session...'s prompt: the last top-level prompt; none sent yet -> empty.
    @Test func newSessionStartsFromTheLastPrompt() {
        var conversation = Conversation()
        #expect(AgentSurfaceRules.newSessionPrompt(in: conversation) == "")
        conversation.apply(.userMessage(UserMessage(id: "u", text: "fix the build", parentToolUseID: nil)))
        conversation.apply(.userMessage(UserMessage(id: "v", text: "and the tests", parentToolUseID: nil)))
        #expect(AgentSurfaceRules.newSessionPrompt(in: conversation) == "and the tests")
    }

    @Test func theBannerNamesTheProviderAndTheReason() {
        #expect(ProviderBannerText.message(for: Self.block) == "Codex isn't available: codex not found")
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
