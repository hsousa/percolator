import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1072: the settings chip's label rule, its summary and the modes ⇧⇥ cycles through.
@Suite(.timeLimit(.minutes(1))) struct SettingsChipTests {
    static let defaults = AgentSettings(effort: "high", permissionMode: "acceptEdits")
    static let codex = ProviderInfo(
        id: ProviderID(rawValue: "codex"), displayName: "Codex", available: true,
        permissionModes: [
            ModeInfo(value: "read", label: "Read only"), ModeInfo(value: "yolo", label: "YOLO", dangerous: true),
            ModeInfo(value: "write", label: "Workspace write"),
        ],
        effortLevels: ["low", "high"])

    static func model(
        _ effective: AgentSettings = AgentSettings(model: "opus", effort: "high", permissionMode: "acceptEdits"),
        defaults: AgentSettings? = defaults, provider: ProviderInfo? = nil, catalog: [ModelInfo] = StatusBarModelTests.catalog
    ) -> StatusBarModel {
        var input = StatusBarModel.Input(
            agent: StatusBarModelTests.agent(settings: effective, effective: effective), projectDefaults: nil, catalog: catalog,
            usage: nil, accountName: "Personal", limitActive: false, provider: provider)
        input.newSessionDefaults = defaults
        return StatusBarModel(input, now: StatusBarModelTests.now, locale: StatusBarModelTests.locale, timeZone: StatusBarModelTests.utc)
    }

    // MARK: Label

    @Test func atTheDefaultsTheChipNamesOnlyTheModel() {
        let model = Self.model()
        #expect(model.chipText(compact: false) == "Opus")
        #expect(model.chipGlyph == nil)
    }

    @Test func onlyWhatDiffersFromANewSessionIsAdded() {
        #expect(Self.model(AgentSettings(model: "opus", effort: "high", permissionMode: "plan")).chipText(compact: false) == "Opus · Plan")
        #expect(Self.model(AgentSettings(model: "opus", effort: "max", permissionMode: "acceptEdits")).chipText(compact: false) == "Opus · Max")
        #expect(
            Self.model(AgentSettings(model: "opus", effort: "max", permissionMode: "bypassPermissions")).chipText(compact: false)
                == "Opus · Max · Bypass permissions")
    }

    @Test func theDefaultIsTheProjectsNotTheBuiltInOne() {
        // A project that opens in Plan: Plan says nothing, Manual does.
        let plan = AgentSettings(effort: "high", permissionMode: "plan")
        #expect(Self.model(AgentSettings(model: "opus", effort: "high", permissionMode: "plan"), defaults: plan).chipText(compact: false) == "Opus")
        #expect(
            Self.model(AgentSettings(model: "opus", effort: "high", permissionMode: "manual"), defaults: plan).chipText(compact: false)
                == "Opus · Manual")
    }

    @Test func claudesDefaultSpellingOfManualMatches() {
        let model = Self.model(
            AgentSettings(model: "opus", permissionMode: "manual"), defaults: AgentSettings(permissionMode: "default"))
        #expect(model.nonDefaultMode == nil)
    }

    @Test func anUnknownDefaultHidesTheEffortAndClaudesManual() {
        let manual = Self.model(AgentSettings(model: "opus", effort: "max", permissionMode: "manual"), defaults: nil)
        #expect(manual.chipText(compact: false) == "Opus")
        let bypass = Self.model(AgentSettings(model: "opus", permissionMode: "bypassPermissions"), defaults: nil)
        #expect(bypass.chipText(compact: false) == "Opus · Bypass permissions")
    }

    @Test func anotherProvidersModeShowsWhileItsDefaultIsUnknown() {
        let model = Self.model(AgentSettings(permissionMode: "read"), defaults: nil, provider: Self.codex, catalog: [])
        #expect(model.chipText(compact: false) == "Codex · Read only")
    }

    @Test func theCompactChipTurnsTheModeIntoAGlyphAndDropsTheEffort() {
        let model = Self.model(AgentSettings(model: "opus", effort: "max", permissionMode: "plan"))
        #expect(model.chipText(compact: true) == "Opus")
        #expect(model.chipGlyph == "diamond")
        #expect(Self.model(AgentSettings(model: "opus", effort: "max", permissionMode: "acceptEdits")).chipGlyph == nil)
    }

    @Test func theSummaryNamesEverySetting() {
        #expect(Self.model().settingsSummary == "Model Opus, Effort High, Permissions Accept edits")
        let bare = Self.model(AgentSettings(), provider: ProviderInfo(id: Self.codex.id, displayName: "Codex", available: true), catalog: [])
        #expect(bare.settingsSummary.isEmpty, "nothing to pick: nothing to say")
    }

    @Test func claudesModesAreDescribedAnotherProvidersAreNot() {
        let model = Self.model()
        #expect(
            model.modes.map { model.modeDescription($0) }
                == ["Asks first", "Edits without asking", "Read-only", "Classifier decides", "Never asks"])
        #expect(Self.model(provider: Self.codex).modeDescription("read") == nil)
    }

    // MARK: ⇧⇥

    @Test func cyclingWalksTheModesAndSkipsTheUnattendedOne() {
        var mode = "manual"
        var seen: [String] = []
        for _ in 0..<5 {
            mode = Self.model(AgentSettings(model: "opus", permissionMode: mode)).nextCycledMode ?? ""
            seen.append(mode)
        }
        #expect(seen == ["acceptEdits", "plan", "auto", "manual", "acceptEdits"])
    }

    @Test func cyclingLeavesBypassForTheNextSafeMode() {
        #expect(Self.model(AgentSettings(model: "opus", permissionMode: "bypassPermissions")).nextCycledMode == "manual")
    }

    @Test func cyclingSkipsAModeTheProviderFlagsDangerous() {
        #expect(Self.model(AgentSettings(permissionMode: "read"), provider: Self.codex).nextCycledMode == "write")
        #expect(Self.model(AgentSettings(permissionMode: "write"), provider: Self.codex).nextCycledMode == "read")
    }

    @Test func cyclingStartsAtTheFirstModeWhenNoneIsKnownAndStopsWithNowhereToGo() {
        #expect(Self.model(AgentSettings(model: "opus"), defaults: nil).nextCycledMode == "manual")
        let one = ProviderInfo(id: Self.codex.id, displayName: "Codex", available: true, permissionModes: [ModeInfo(value: "read", label: "Read only")])
        #expect(Self.model(AgentSettings(permissionMode: "read"), provider: one).nextCycledMode == nil)
        #expect(Self.model(provider: ProviderInfo(id: Self.codex.id, displayName: "Codex", available: true)).nextCycledMode == nil)
    }
}

/// #1072: the settings menu's rows, checks, badges and actions.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SettingsMenuTests {
    static func nodes(_ model: StatusBarModel = SettingsChipTests.model(), account: ComposerAccountRow? = nil) -> [SettingsMenuNode] {
        SettingsMenu.nodes(model, account: account)
    }

    static func submenu(_ id: String, in nodes: [SettingsMenuNode]) -> SettingsMenuNode {
        nodes.first { $0.id == id } ?? .separator
    }

    @Test func theMenuHasThreeSubmenusShowingTheirValues() {
        let nodes = Self.nodes()
        #expect(nodes.map(\.id) == ["status-model", "status-effort", "status-mode"])
        #expect(nodes.map(\.kind) == [.submenu, .submenu, .submenu])
        #expect(nodes.map(\.title) == ["Model", "Effort", "Permissions"])
        #expect(nodes.map(\.badge) == ["Opus", "High", "Accept edits"])
    }

    @Test func modelsKeepPrimaryAndOtherModels() {
        let models = Self.submenu("status-model", in: Self.nodes()).children
        #expect(models.map(\.id) == ["status-model-alias-default", "status-model-opus", "status-model-haiku", nil, "status-model-other"])
        #expect(models.map(\.isChecked) == [false, true, false, false, false])
        #expect(models[1].subtitle == "Complex work")
        #expect(models[4].children.map(\.id) == ["status-model-claude-sonnet-4-5"])
        let model = SettingsChipTests.model()
        #expect(models[2].action == .pick(.model, model.pickModel("haiku")))
    }

    @Test func effortsAreACheckedList() {
        let model = SettingsChipTests.model()
        let efforts = Self.submenu("status-effort", in: Self.nodes(model)).children
        #expect(efforts.map(\.title) == ["Low", "Medium", "High", "Extra high", "Max"])
        #expect(efforts.filter(\.isChecked).map(\.id) == ["status-effort-high"])
        #expect(efforts[0].action == .pick(.effort, model.pickEffort("low")))
    }

    @Test func permissionRowsDescribeThemselvesAndMarkTheProjectDefault() {
        let model = SettingsChipTests.model(AgentSettings(model: "opus", permissionMode: "plan"))
        let modes = Self.submenu("status-mode", in: Self.nodes(model)).children
        #expect(modes.map(\.badge) == ["Asks first", "Default", "Read-only", "Classifier decides", "Never asks"])
        #expect(modes.filter(\.isChecked).map(\.id) == ["status-mode-plan"])
        #expect(modes.map(\.symbol) == model.modes.map { StatusBarModel.modeSymbol($0) })
        #expect(modes[0].action == .pick(.mode, model.pickMode("manual")))
    }

    @Test func aProvidersMissingListsLeaveNoRow() {
        let bare = ProviderInfo(id: SettingsChipTests.codex.id, displayName: "Codex", available: true)
        #expect(Self.nodes(SettingsChipTests.model(provider: bare, catalog: [])).isEmpty)
    }

    @Test func aRefusedModelSaysWhyFirst() {
        var input = ComposerToolbarHostedTests.input
        input.agent.modelProblem = AgentModelProblem(model: "opus", source: .agent)
        let model = StatusBarModel(input, now: .now)
        let rows = Self.submenu("status-model", in: Self.nodes(model)).children
        #expect(rows.first?.kind == .note)
        #expect(rows.first?.id == "status-model-problem")
        #expect(rows.first?.title == model.modelProblemNote)
        #expect(rows.dropFirst().first?.kind == .separator)
    }

    // MARK: Provider and account

    static func account(
        selection: ProviderAccountChoice? = nil, codexAvailable: Bool = true, offersSetUp: Bool = true
    ) -> ComposerAccountRow {
        let claude = ProviderInfo(id: .claude, displayName: "Claude", available: true)
        let codex = ProviderInfo(id: SettingsChipTests.codex.id, displayName: "Codex", available: codexAvailable)
        let picked = selection ?? ProviderAccountChoice(provider: .claude, accountID: Account.systemID(for: .claude))
        let groups = ProviderAccountChoices.groups(
            providers: [claude, codex], accounts: [], globalDefaults: [:], offersInherit: false, selection: picked)
        var setUp: (@MainActor (ProviderID) -> Void)?
        if offersSetUp { setUp = { @MainActor _ in } }
        return ComposerAccountRow(id: "account", groups: groups, selection: picked, onSelect: { _ in }, onSetUp: setUp)
    }

    @Test func theProviderRowLeadsTheMenu() {
        let nodes = Self.nodes(account: Self.account())
        #expect(nodes.map(\.kind) == [.submenu, .separator, .submenu, .submenu, .submenu])
        #expect(nodes[0].id == "account")
        #expect(nodes[0].title == "Claude · System")
        #expect(nodes[0].icon != nil)
    }

    @Test func accountsAreGroupedByProviderWithAddAccountLast() {
        let rows = Self.nodes(account: Self.account())[0].children
        #expect(rows.map(\.kind) == [.header, .item, .separator, .header, .item, .separator, .item])
        #expect(rows.filter { $0.kind == .header }.map(\.title) == ["Claude", "Codex"])
        #expect(rows[1].isChecked)
        #expect(!rows[4].isChecked)
        #expect(rows[4].action == .account(ProviderAccountChoice(
            provider: SettingsChipTests.codex.id, accountID: Account.systemID(for: SettingsChipTests.codex.id))))
        #expect(rows[6].id == "composer-add-account")
        #expect(rows[6].title == "Add account…")
        #expect(rows[6].action == .setUp(.claude))
    }

    @Test func anUnavailableProviderIsListedDisabledWithASetUpItem() {
        let rows = Self.nodes(account: Self.account(codexAvailable: false))[0].children
        #expect(rows.first { $0.kind == .header && $0.title.hasPrefix("Codex") }?.title == "Codex (unavailable)")
        let system = rows[4]
        #expect(!system.isEnabled && system.help != nil)
        let setUp = rows.first { $0.id == "account-setup-codex" }
        #expect(setUp?.title == "Set up Codex…")
        #expect(setUp?.action == .setUp(SettingsChipTests.codex.id))
    }

    @Test func aSignedOutOrRemovedAccountWarns() {
        let claude = ProviderInfo(id: .claude, displayName: "Claude", available: true)
        var old = Account(id: "old", provider: "claude", label: "Old", createdAt: .now)
        old.needsReauth = true
        let selection = ProviderAccountChoice(provider: .claude, accountID: "gone")
        let groups = ProviderAccountChoices.groups(
            providers: [claude], accounts: [old], globalDefaults: [:], offersInherit: false, selection: selection)
        let account = ComposerAccountRow(id: "account", groups: groups, selection: selection, onSelect: { _ in }, onSetUp: nil)
        let rows = Self.nodes(account: account)[0].children.filter { $0.kind == .item }
        #expect(rows.map(\.symbol) == [nil, "exclamationmark.triangle.fill", "exclamationmark.triangle.fill"])
        #expect(rows.map(\.help) == [nil, "Needs sign-in again", "The account was removed"])
    }

    @Test func withoutSettingsToOpenNothingOffersThem() {
        let rows = Self.nodes(account: Self.account(codexAvailable: false, offersSetUp: false))[0].children
        #expect(!rows.contains { if case .setUp = $0.action { true } else { false } })
        #expect(rows.last?.kind != .separator)
    }
}
