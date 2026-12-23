import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentNoticeTests {
    private let codex = ProviderInfo(id: .codex, displayName: "Codex", available: true)
    private let claude = ProviderInfo(id: .claude, displayName: "Claude", available: true)

    private func provider(
        _ recovery: ProviderRecovery, state: ProviderRecoveryState = ProviderRecoveryState(), block: ProviderBlock = AgentSurfaceRulesTests.block
    ) -> Notice {
        AgentNoticeCard.providerUnavailable(block, recovery: recovery, state: state, offersNewSession: true, offersArchive: true)
    }

    @Test func anUnavailableProviderOffersWhatTheHostCanDo() {
        let bare = provider(ProviderRecovery())
        #expect(bare.kind == .providerUnavailable && bare.severity == .error && !bare.isEvent)
        #expect(bare.actions.map(\.id) == [AgentNoticeCard.newSession, AgentNoticeCard.archive])
        #expect(bare.details.map(\.id) == ["provider-unavailable-note"])
        let full = provider(ProviderRecovery(checkAgain: { nil }, openSettings: {}))
        #expect(full.actions.map(\.id) == [AgentNoticeCard.checkAgain, AgentNoticeCard.openSettings, AgentNoticeCard.newSession, AgentNoticeCard.archive])
    }

    @Test func aSwitchReplacesNewSessionAndIsAMenuOnlyForSeveralTargets() {
        let one = provider(ProviderRecovery(offer: .inPlace([codex]), onSwitch: { _ in nil }))
        #expect(one.actions.map(\.id) == [AgentNoticeCard.switchProvider, AgentNoticeCard.archive])
        #expect(one.actions[0].choices == nil && one.actions[0].title == "Switch to Codex")
        let two = provider(ProviderRecovery(offer: .inPlace([codex, claude]), onSwitch: { _ in nil }))
        #expect(two.actions[0].choices?.map(\.value) == ["codex", "claude"])
        // Targets nobody can switch to are no offer.
        #expect(provider(ProviderRecovery(offer: .inPlace([codex]))).actions.map(\.id) == [AgentNoticeCard.newSession, AgentNoticeCard.archive])
    }

    @Test func aCheckUnderWayDisablesItsButtonsAndItsAnswerIsALine() {
        let recovery = ProviderRecovery(checkAgain: { nil }, offer: .inPlace([codex]), onSwitch: { _ in nil })
        let checking = provider(recovery, state: ProviderRecoveryState(isChecking: true))
        #expect(checking.actions[0].isBusy && checking.actions[0].isDisabled && checking.actions[1].isDisabled)
        let answered = provider(recovery, state: ProviderRecoveryState(result: "Still unavailable."))
        #expect(answered.details.last == .init("Still unavailable.", id: "provider-unavailable-result", isError: true))
    }

    @Test func aMissingCLISaysWhereItWasLookedFor() {
        var block = AgentSurfaceRulesTests.block
        block.searchedPath = "~/bin"
        let notice = provider(ProviderRecovery(), block: block)
        #expect(notice.titleHelp == "Searched: ~/bin")
        #expect(notice.details.first == .init("Searched: ~/bin", id: "provider-unavailable-searched", isOneLine: true))
    }

    /// The surface is kept across agents (ADR 0016): one's Check Again result never shows under another.
    @Test func recoveryStateBelongsToItsAgent() {
        let host = HostID(rawValue: "h")
        let first = AgentID(host: host, local: "1"), second = AgentID(host: host, local: "2")
        let state = ProviderRecoveryState(agent: first, isChecking: true, result: "r")
        #expect(state.of(first) == state)
        #expect(state.of(second) == ProviderRecoveryState(agent: second))
    }

    @Test func aRefusedModelOffersTheOthers() {
        let models = [ModelInfo(value: "opus", displayName: "Opus"), ModelInfo(value: "claude-old", displayName: "Old")]
        let host = AgentNoticeCard.modelProblem(AgentModelProblem(model: "claude-old", source: .host), providerName: "Claude", models: models)
        #expect(host.severity == .error && host.title == "Claude can't use the model claude-old")
        #expect(host.actions.map(\.id) == [AgentNoticeCard.useDefaultModel, AgentNoticeCard.pickModel])
        #expect(host.actions[1].choices == [.init(id: "model-problem-pick-opus", value: "opus", title: "Opus")])
        let shared = AgentNoticeCard.modelProblem(AgentModelProblem(model: nil, source: .projectShared), providerName: "Claude", models: models)
        #expect(shared.actions.map(\.id) == [AgentNoticeCard.pickModel] && shared.actions[0].choices?.count == 2)
    }

    @Test func aLimitIsAWarningUntilItsReset() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let limit = AgentLimit(kind: .weekly, resetsAt: now.addingTimeInterval(3600))
        func model(_ date: Date, switches: Bool = false) -> LimitBannerModel {
            LimitBannerModel(limit: limit, accountName: "Work", canSwitchAccount: switches, now: date)
        }
        let notice = try #require(AgentNoticeCard.limit(model(now), accounts: [], offersUsage: true))
        #expect(notice.severity == .warning && notice.title == "Weekly limit reached")
        #expect(notice.details.count == 1 && notice.details[0].text.hasSuffix(" · Work"))
        #expect(notice.actions.map(\.id) == [AgentNoticeCard.usage])
        #expect(try #require(AgentNoticeCard.limit(model(now, switches: true), accounts: [], offersUsage: false)).actions.map(\.id)
            == [AgentNoticeCard.switchAccount])
        #expect(AgentNoticeCard.limit(model(now.addingTimeInterval(3601)), accounts: [], offersUsage: true) == nil)
    }

    @Test func theClockIsReadAgainOnlyWhileALimitShows() {
        let start = Date(timeIntervalSince1970: 0)
        #expect(Array(LimitSchedule(isLimited: false).entries(from: start, mode: .normal)) == [start])
        #expect(Array(LimitSchedule(isLimited: true).entries(from: start, mode: .normal).prefix(3)) == [0, 30, 60].map(start.addingTimeInterval))
    }

    // MARK: The other surfaces' notices

    @Test func aPreviewsNoticeKeepsItsActionsAndTone() {
        let outside = EditorPresentation.Notice(tint: .info, symbol: "lock", text: "Outside", editAnyway: true, saveCopy: true, id: "preview-notice-text").card
        #expect(outside.severity == .info && outside.symbol == "lock" && outside.titleID == "preview-notice-text")
        #expect(outside.actions.map(\.id) == ["preview-edit-anyway", "preview-save-copy"])
        // Still true, however informational: never dismissed.
        #expect(!outside.isEvent && !outside.leavesByItself)
        let deleted = EditorPresentation.Notice(tint: .warning, symbol: "trash", text: "Deleted", editAnyway: false, id: "x").card
        #expect(deleted.severity == .warning && deleted.actions.isEmpty)
    }

    @Test func aPanelsRefusalIsAnEventAndItsFailedRunACondition() {
        let refused = PanelNotices.refused("No")
        #expect(refused.isEvent && !refused.leavesByItself && refused.severity == .warning)
        var error = PanelRunError(message: "Exit 1", stderr: "boom", exitCode: 1, at: Date(timeIntervalSince1970: 0))
        let failed = PanelNotices.runFailed(error, canRetry: true)
        #expect(failed.severity == .error && !failed.isEvent && failed.actions.map(\.id) == [PanelIDs.retry])
        #expect(failed.disclosure?.contains("boom") == true)
        error.stderr = ""
        #expect(PanelNotices.runFailed(error, canRetry: false).disclosure == nil)
        #expect(PanelNotices.runFailed(error, canRetry: false).actions.isEmpty)
        #expect(NoticeKind.panelRun.rawValue == PanelIDs.banner)
    }

    @Test func aFailedRelistOffersRetry() {
        let notice = FilesSurfaceView.rootNotice("Gone")
        #expect(notice.severity == .warning && notice.titleID == "files-tree-error" && notice.actions.map(\.id) == ["files-tree-retry"])
    }
}
