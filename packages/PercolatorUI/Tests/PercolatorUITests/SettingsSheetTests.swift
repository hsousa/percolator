import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1077: the iOS settings sheet's rows and pushed pages, and the toolbar state that presents it.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SettingsSheetModelTests {
    static func sheet(_ model: StatusBarModel = SettingsChipTests.model(), account: ComposerAccountRow? = nil) -> SettingsSheetModel {
        SettingsSheetModel(model, account: account)
    }

    @Test func theRootListsEachSettingWithItsValue() {
        let sheet = Self.sheet()
        #expect(sheet.rows.map(\.id) == ["status-model", "status-effort", "status-mode"])
        #expect(sheet.rows.map(\.badge) == ["Opus", "High", "Accept edits"])
    }

    @Test func theAccountRowLeadsTheRoot() {
        let sheet = Self.sheet(account: SettingsMenuTests.account())
        #expect(sheet.rows.map(\.id) == ["account", "status-model", "status-effort", "status-mode"])
    }

    @Test func theFooterSaysChangesApplyNowOnlyToARunningAgent() {
        #expect(Self.sheet().footer == "Changes apply to this agent right away.")
        #expect(Self.sheet(account: SettingsMenuTests.account()).footer == nil, "New Session: no agent yet")
    }

    @Test func aPageIsFoundAtAnyDepth() {
        let sheet = Self.sheet()
        #expect(sheet.page("status-mode")?.title == "Permissions")
        #expect(sheet.page("status-model-other")?.children.map(\.id) == ["status-model-claude-sonnet-4-5"])
        #expect(sheet.page("status-model-opus") == nil, "a row, not a page")
        #expect(sheet.page("nope") == nil)
    }

    @Test func separatorsAndHeadersSplitAPageIntoSections() {
        let accounts = Self.sheet(account: SettingsMenuTests.account()).page("account")
        let sections = SettingsSheetModel.sections(accounts?.children ?? [])
        #expect(sections.map(\.title) == ["Claude", "Codex", nil])
        #expect(sections.map(\.rows.count) == [1, 1, 1])
        #expect(sections.last?.rows.first?.id == "composer-add-account")
        let models = SettingsSheetModel.sections(Self.sheet().page("status-model")?.children ?? [])
        #expect(models.map { $0.rows.map(\.id) } == [["status-model-alias-default", "status-model-opus", "status-model-haiku"], ["status-model-other"]])
    }

    @Test func anUnavailableProvidersSectionSaysWhy() {
        let accounts = Self.sheet(account: SettingsMenuTests.account(codexAvailable: false)).page("account")
        let codex = SettingsSheetModel.sections(accounts?.children ?? []).first { $0.title?.hasPrefix("Codex") == true }
        #expect(codex?.help != nil)
    }

    @Test func aPushedPageWhoseListVanishesPopsBackToWhatIsLeft() {
        let sheet = Self.sheet()
        #expect(sheet.reachable(["status-model", "status-model-other"]) == ["status-model", "status-model-other"])
        let bare = ProviderInfo(id: SettingsChipTests.codex.id, displayName: "Codex", available: true)
        #expect(Self.sheet(SettingsChipTests.model(provider: bare, catalog: [])).reachable(["status-mode"]).isEmpty)
        #expect(sheet.reachable(["status-model", "gone", "status-model-other"]) == ["status-model"])
        #expect(sheet.reachable(["status-model-other"]).isEmpty, "not a root page")
    }

    @Test func eachSettingRowNamesItsField() {
        #expect(Self.sheet().rows.map { SettingsSheetModel.field(of: $0) } == [.model, .effort, .mode])
        #expect(SettingsSheetModel.field(of: Self.sheet(account: SettingsMenuTests.account()).rows[0]) == nil)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct SettingsSheetStateTests {
    @Test func theSheetOpensAndAgentSwitchClosesIt() {
        let state = StatusBarState()
        state.openSettingsSheet()
        #expect(state.showsSettingsSheet)
        state.endPresentations()
        #expect(!state.showsSettingsSheet)
    }

    @Test func theSheetStaysShutWhileAPickIsInFlight() async {
        let state = StatusBarState()
        let (gate, release) = AsyncStream<Void>.makeStream()
        state.run(.mode, AgentSettings()) { _ in for await _ in gate {} }
        state.openSettingsSheet()
        #expect(!state.showsSettingsSheet)
        release.finish()
    }

    /// An alert can't present over the sheet: it waits until the sheet is off screen.
    @Test func aRefusalClosesTheSheetAndShowsOnceItIsGone() {
        let state = StatusBarState()
        state.openSettingsSheet()
        state.settingsSheetAppeared()
        #expect(!state.showsRefusal(true))
        state.refusalArrived()
        #expect(!state.showsSettingsSheet)
        #expect(!state.showsRefusal(true), "still dismissing")
        state.settingsSheetDismissed()
        #expect(state.showsRefusal(true))
        #expect(!state.showsRefusal(false))
    }

    @Test func aRefusalWithTheSheetClosedShowsAtOnceAndOtherAgentsStartClean() {
        let state = StatusBarState()
        #expect(state.showsRefusal(true))
        state.openSettingsSheet()
        state.settingsSheetAppeared()
        state.endPresentations()
        #expect(state.showsRefusal(true), "the sheet went with the toolbar")
    }

    /// What presents something of its own ("Add account…") waits for the sheet to be gone.
    @Test func anActionThatLeavesTheSheetRunsOnceItIsDismissed() {
        let state = StatusBarState()
        var runs = 0
        state.openSettingsSheet()
        state.settingsSheetAppeared()
        state.closeSettingsSheet { runs += 1 }
        #expect(!state.showsSettingsSheet)
        #expect(runs == 0)
        state.settingsSheetDismissed()
        state.settingsSheetDismissed()
        #expect(runs == 1)
        state.closeSettingsSheet { runs += 1 }
        state.endPresentations()
        state.settingsSheetDismissed()
        #expect(runs == 1, "another agent's toolbar runs nothing")
    }

    @Test func theToolbarRedrawsForANewRefusal() {
        var one = ComposerToolbarHostedTests.toolbar()
        let state = one.state
        var two = ComposerToolbarHostedTests.toolbar(state: state)
        #expect(one == two)
        two.refusal = PickRefusal(message: "no", dismiss: {})
        #expect(one != two)
        one.refusal = PickRefusal(message: "no", dismiss: {})
        #expect(one == two)
    }
}
