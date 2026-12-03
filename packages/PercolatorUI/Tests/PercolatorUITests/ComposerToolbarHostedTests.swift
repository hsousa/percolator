#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #1071: the composer's toolbar row draws at every width (each ladder step builds), and its height never depends on
/// what it shows.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerToolbarHostedTests {
    static let input: StatusBarModel.Input = {
        let settings = AgentSettings(model: "opus", effort: "high", permissionMode: "plan")
        return StatusBarModel.Input(
            agent: StatusBarModelTests.agent(settings: settings, effective: settings, context: ContextUsage(usedTokens: 68_000, windowTokens: 200_000)),
            // No provider: Claude's built-in models, efforts and usage windows, so every menu draws.
            projectDefaults: nil, catalog: StatusBarModelTests.catalog, usage: nil, accountName: "Work", limitActive: false)
    }()

    static var limited: StatusBarModel.Input {
        var input = Self.input
        input.usage = AccountUsage(
            fiveHour: UsageWindow(utilization: 0.97, resetsAt: Date().addingTimeInterval(3600), durationMinutes: 300),
            updatedAt: Date(), plan: nil)
        input.limitActive = true
        input.limitResetsAt = Date().addingTimeInterval(1800)
        return input
    }

    static func toolbar(_ input: StatusBarModel.Input = input, state: StatusBarState = StatusBarState(), tasks: Int = 0) -> ComposerToolbar {
        ComposerToolbar(input: input, onPick: { _ in }, state: state, runningTasks: { tasks }, onOpenTasks: {})
    }

    private func host(_ view: some View, width: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: width))
        return window
    }

    private func height(_ toolbar: ComposerToolbar, width: CGFloat = 1000) async -> CGFloat {
        let window = host(toolbar, width: width)
        await runMainLoop(for: 0.05)
        defer { window.close() }
        return window.contentView?.fittingSize.height ?? 0
    }

    @Test(arguments: [1000.0, 420, 330, 260, 200, 120] as [CGFloat])
    func theRowDrawsAtEveryWidth(width: CGFloat) async {
        #expect(await height(Self.toolbar(tasks: 2), width: width) > 0)
    }

    /// #936: a limit in force never drops, so a row with its chip draws at every width, popover anchor included.
    @Test(arguments: [1000.0, 420, 260, 120] as [CGFloat])
    func theRowWithALimitChipDrawsAtEveryWidth(width: CGFloat) async {
        let state = StatusBarState()
        state.showsUsage = true
        #expect(await height(Self.toolbar(Self.limited, state: state), width: width) > 0)
    }

    /// #947: the row's height never depends on what it shows (the limit chip, the critical gauge, the tasks badge).
    @Test func theRowIsAsTallWithAChipACriticalGaugeOrTasksAsWithout() async {
        let plain = await height(Self.toolbar())
        var critical = Self.input
        critical.agent = StatusBarModelTests.agent(
            settings: AgentSettings(model: "opus", effort: "high"), effective: AgentSettings(model: "opus", effort: "high"),
            context: ContextUsage(usedTokens: 195_000, windowTokens: 200_000))
        #expect(plain == ComposerMetrics.statusBarRowHeight)
        #expect(await height(Self.toolbar(Self.limited)) == plain)
        #expect(await height(Self.toolbar(critical)) == plain)
        #expect(await height(Self.toolbar(tasks: 3)) == plain)
    }

    /// The bubble with its toolbar row draws idle and mid-turn (Stop, Send beside it with text) at every width: the
    /// buttons never go, so even the narrowest bubble keeps a row.
    @Test(arguments: [false, true], [900.0, 300, 160] as [CGFloat])
    func theBubbleDrawsIdleAndMidTurn(turn: Bool, width: CGFloat) async {
        let session = AgentSession(agent: ComposerWiringTests.agent, source: { nil })
        let composer = Composer(
            session: session, isTurnActive: turn, focus: .constant(false), initialText: turn ? "queued" : "",
            toolbar: Self.toolbar(tasks: 1), model: ComposerModel())
        let window = host(composer, width: width)
        await runMainLoop(for: 0.05)
        defer { window.close() }
        #expect((window.contentView?.fittingSize.height ?? 0) >= ComposerMetrics.buttonSide)
    }

    /// Inside the composer the toolbar is rebuilt on every keystroke: it compares by its data (never its closures), so
    /// `.equatable()` skips its body until something it shows changes.
    @Test func theToolbarComparesByWhatItShowsNotItsClosures() {
        let state = StatusBarState()
        func toolbar(_ input: StatusBarModel.Input = Self.input, state: StatusBarState = state, tasks: Bool = true,
                     clear: Bool = true) -> ComposerToolbar {
            let running: (@MainActor () -> Int)? = tasks ? { @MainActor in 1 } : nil
            return ComposerToolbar(
                input: input, context: { nil }, onPick: { _ in }, state: state, runningTasks: running,
                onOpenTasks: tasks ? {} : nil,
                contextActions: ContextActions(
                    providerListsCommands: true, known: [], canClear: clear, disabled: nil, isTurnActive: false,
                    compact: {}, clear: {}))
        }
        #expect(toolbar() == toolbar(), "fresh closures, same data")
        #expect(toolbar() != toolbar(Self.limited))
        #expect(toolbar() != toolbar(state: StatusBarState()), "another agent's state")
        #expect(toolbar() != toolbar(tasks: false))
        #expect(toolbar() != toolbar(clear: false))
    }

    /// A folded foldable's cover screen: past the ladder's last step the bubble still takes only the width it is
    /// offered, never widening the agent surface around it (which then centred past the screen's leading edge).
    @Test(arguments: [false, true], [300.0, 160] as [CGFloat])
    func theBubbleNeverAsksForMoreThanItsWidth(turn: Bool, width: CGFloat) {
        let session = AgentSession(agent: ComposerWiringTests.agent, source: { nil })
        let composer = Composer(
            session: session, isTurnActive: turn, focus: .constant(false), initialText: "",
            toolbar: Self.toolbar(Self.limited, tasks: 2), model: ComposerModel())
        let size = NSHostingController(rootView: composer).sizeThatFits(in: CGSize(width: width, height: 1000))
        #expect(size.width <= width)
    }

    /// The compact step is narrower than the full one, so the ladder has somewhere to go.
    @Test func theCompactChipIsNarrowerThanTheFullOne() {
        var input = Self.input
        input.newSessionDefaults = AgentSettings(effort: "medium", permissionMode: "manual")
        let model = StatusBarModel(input, now: .now)
        func width(_ step: ComposerToolbarLadder) -> CGFloat {
            let label = SettingsChipLabel(
                text: model.chipText(compact: step.compactsSettings), symbol: step.compactsSettings ? model.chipGlyph : nil)
            return NSHostingView(rootView: label.fixedSize()).fittingSize.width
        }
        #expect(width(.glyphSettings) < width(.full))
    }

    // MARK: Settings chip (#1072)

    /// Records what the toolbar sends.
    @MainActor final class Picks {
        var sent: [AgentSettings] = []
    }

    static func chipToolbar(
        _ picks: Picks, state: StatusBarState = StatusBarState(), input: StatusBarModel.Input = input,
        account: ComposerAccountRow? = nil, source: ((ComposerToolbar.Field) -> String?)? = nil
    ) -> ComposerToolbar {
        ComposerToolbar(input: input, onPick: { picks.sent.append($0) }, state: state, source: source, account: account)
    }

    @Test func shiftTabSendsTheNextSafeMode() async {
        let picks = Picks()
        let toolbar = Self.chipToolbar(picks)
        #expect(toolbar.cycleMode())
        #expect(toolbar.state.pending == .mode)
        #expect(toolbar.cycleMode(), "a second press while the first is in flight is taken and sends nothing")
        #expect(await waitFor { toolbar.state.pending == nil })
        #expect(picks.sent == [AgentSettings(model: "opus", effort: "high", permissionMode: "auto")])
    }

    /// A mode the agent refused to switch to (its stored pick, never in force) doesn't hold the cycle: the next press
    /// goes past it.
    @Test func shiftTabGoesPastAModeThatNeverTookHold() async {
        let picks = Picks()
        let state = StatusBarState()
        #expect(Self.chipToolbar(picks, state: state).cycleMode())
        #expect(await waitFor { state.pending == nil })
        // The daemon stored `auto`; what runs is still `plan`.
        var refused = Self.input
        refused.agent.settings?.permissionMode = "auto"
        #expect(Self.chipToolbar(picks, state: state, input: refused).cycleMode())
        #expect(await waitFor { state.pending == nil })
        #expect(picks.sent.map(\.permissionMode) == ["auto", "manual"])
    }

    /// Back on the same mode by another pick, the cycle takes the same step again.
    @Test func shiftTabRepeatsAStepOnceAnotherPickWasStored() async {
        let picks = Picks()
        let state = StatusBarState()
        #expect(Self.chipToolbar(picks, state: state).cycleMode())
        #expect(await waitFor { state.pending == nil })
        #expect(Self.chipToolbar(picks, state: state).cycleMode())
        #expect(await waitFor { state.pending == nil })
        #expect(picks.sent.map(\.permissionMode) == ["auto", "auto"])
    }

    /// No host list yet (starting, disconnected): the picked provider isn't shown as unavailable.
    @Test func anUnreportedProviderListWarnsOfNothing() {
        let selection = ProviderAccountChoice(provider: .claude, accountID: Account.systemID(for: .claude))
        let groups = ProviderAccountChoices.groups(
            providers: [], accounts: [], globalDefaults: [:], offersInherit: false, selection: selection)
        let account = ComposerAccountRow(id: "account", groups: groups, selection: selection, onSelect: { _ in }, onSetUp: nil)
        let toolbar = Self.chipToolbar(Picks(), account: account)
        let model = StatusBarModel(Self.input, now: .now)
        #expect(toolbar.accountProblem == nil)
        let row = SettingsMenu.nodes(model, account: account)[0]
        #expect(row.symbol == nil && row.help == nil)
        #expect(row.children.map(\.title).first == "Claude")
        #expect(row.children.dropFirst().allSatisfy { $0.isEnabled })
    }

    @Test func thereIsASettingsChipOnlyWithSomethingToPick() {
        #expect(Self.chipToolbar(Picks()).showsSettings)
        var input = Self.input
        input.provider = ProviderInfo(id: ProviderID("codex"), displayName: "Codex", available: true)
        input.catalog = []
        #expect(!Self.chipToolbar(Picks(), input: input).showsSettings)
    }

    @Test func theMenuOpensAboveItsAnchorWhateverTheViewsAxis() {
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 24)
        #expect(SettingsMenuPresenter.origin(bounds: bounds, flipped: false, menuHeight: 100) == CGPoint(x: 0, y: 124 + Spacing.xs))
        #expect(SettingsMenuPresenter.origin(bounds: bounds, flipped: true, menuHeight: 100) == CGPoint(x: 0, y: -100 - Spacing.xs))
    }

    @Test func aProvidersMenuImageIsDrawn() {
        #expect(ProviderMark.menuImage(for: ProviderIcon.icon(for: nil)) != nil)
        let tinted = ProviderMark.menuNSImage(for: ProviderIcon.icon(for: nil), tinted: true)
        #expect(tinted?.isTemplate == false, "Claude's mark draws in its colour")
        let codex = ProviderIcon(assetName: "codex", symbol: "c.square.fill")
        #expect(ProviderMark.menuNSImage(for: codex, tinted: true)?.isTemplate == true, "a monochrome mark stays a template")
    }

    /// The value column clears every title in its menu by the gap, so values line up and never touch a title.
    @Test func theMenuValuesLineUpPastTheLongestTitle() throws {
        let nodes = SettingsMenu.nodes(StatusBarModel(Self.input, now: .now), account: nil)
        let column = try #require(SettingsNSMenu.valueColumn(nodes))
        let font = NSFont.menuFont(ofSize: 0)
        let longest = nodes.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        #expect(column >= longest + SettingsNSMenu.valueGap)
        #expect(SettingsNSMenu.valueColumn([SettingsMenuNode(kind: .item, title: "Low")]) == nil)
    }

    /// The Settings default-account picker keeps its form label.
    @Test func theProviderAccountPickerStillDraws() {
        let selection = ProviderAccountChoice(provider: .claude, accountID: nil)
        let picker = ProviderAccountPicker(title: "Provider & Account", id: "p", groups: [], selection: .constant(selection))
        #expect(NSHostingView(rootView: Form { picker }.frame(width: 300, height: 100)).fittingSize.width > 0)
    }

    @Test func shiftTabWithoutAModeIsNotTaken() {
        var input = Self.input
        input.provider = ProviderInfo(id: ProviderID("codex"), displayName: "Codex", available: true)
        #expect(!Self.chipToolbar(Picks(), input: input).cycleMode())
    }

    @Test func theComposerRoutesOnlyShiftTabToTheModeAndNotWhileDisabled() async {
        let picks = Picks()
        let toolbar = Self.chipToolbar(picks)
        let session = AgentSession(agent: ComposerWiringTests.agent, source: { nil })
        func composer(_ disabled: ComposerDisabledReason?, toolbar: ComposerToolbar?) -> Composer {
            Composer(session: session, isTurnActive: false, focus: .constant(true), disabled: disabled, toolbar: toolbar, model: ComposerModel())
        }
        #expect(!composer(nil, toolbar: toolbar).handleModeKey(.tab))
        #expect(!composer(.providerUnavailable, toolbar: toolbar).handleModeKey(.backTab))
        #expect(!composer(nil, toolbar: nil).handleModeKey(.backTab))
        #expect(composer(nil, toolbar: toolbar).handleModeKey(.backTab))
        #expect(await waitFor { picks.sent.count == 1 })
    }

    @Test func theSettingsShortcutBindsOnTheFieldOrTheFocusedSurfaceOnly() {
        #expect(ComposerState.bindsSettingsShortcut(hasChip: true, fieldFocused: true, surfaceHasFocus: false))
        #expect(ComposerState.bindsSettingsShortcut(hasChip: true, fieldFocused: false, surfaceHasFocus: true))
        #expect(!ComposerState.bindsSettingsShortcut(hasChip: true, fieldFocused: false, surfaceHasFocus: false))
        #expect(!ComposerState.bindsSettingsShortcut(hasChip: false, fieldFocused: true, surfaceHasFocus: true))
    }

    @Test func aMenuRequestIsTakenOnceAndNeverAnotherAgents() async {
        let state = StatusBarState()
        let coordinator = SettingsMenuPresenter.Coordinator(state: state)
        #expect(!coordinator.takes(state.menuRequests, of: state))
        state.requestMenu()
        #expect(coordinator.takes(state.menuRequests, of: state))
        #expect(!coordinator.takes(state.menuRequests, of: state))
        let other = StatusBarState()
        other.requestMenu()
        #expect(!coordinator.takes(other.menuRequests, of: other), "an agent switch opens nothing")
        let busy = StatusBarState()
        busy.run(.model, AgentSettings(), { _ in })
        busy.requestMenu()
        #expect(busy.menuRequests == 0, "the chip is disabled while a pick is in flight")
        #expect(await waitFor { busy.pending == nil })
    }

    @Test func theNativeMenuCarriesChecksValuesIdsAndRunsPicks() async throws {
        let picks = Picks()
        let toolbar = Self.chipToolbar(picks)
        let model = StatusBarModel(Self.input, now: .now)
        let menu = SettingsNSMenu.make(SettingsMenu.nodes(model, account: nil)) { toolbar.perform($0) }
        // Values are plain secondary text after a right tab, never a badge capsule.
        #expect(menu.items.allSatisfy { $0.badge == nil })
        #expect(menu.items.map { $0.attributedTitle?.string } == ["Model\tOpus", "Effort\tHigh", "Permissions\tPlan"])
        #expect(menu.items.map { $0.identifier?.rawValue } == ["status-model", "status-effort", "status-mode"])
        let modes = try #require(menu.items.last?.submenu)
        #expect(modes.items.filter { $0.state == .on }.map { $0.identifier?.rawValue } == ["status-mode-plan"])
        #expect(modes.items.allSatisfy { $0.image != nil })
        let efforts = try #require(menu.items[1].submenu)
        let low = try #require(efforts.items.first as? SettingsMenuItem)
        low.run()
        #expect(await waitFor { toolbar.state.pending == nil && picks.sent.count == 1 })
        #expect(picks.sent.first?.effort == "low")
    }

    @Test func theNativeMenuDrawsTheAccountRowAndItsActionsReachIt() throws {
        var chosen: [ProviderAccountChoice] = []
        var setUp: [ProviderID] = []
        let base = SettingsMenuTests.account(codexAvailable: false)
        let account = ComposerAccountRow(
            id: base.id, groups: base.groups, selection: base.selection, onSelect: { chosen.append($0) }, onSetUp: { setUp.append($0) })
        let toolbar = Self.chipToolbar(Picks(), account: account)
        let model = StatusBarModel(Self.input, now: .now)
        let menu = SettingsNSMenu.make(SettingsMenu.nodes(model, account: account)) { toolbar.perform($0) }
        let rows = try #require(menu.items.first?.submenu)
        #expect(menu.items.first?.image != nil, "the provider's mark")
        #expect(rows.items.first?.isSectionHeader == true)
        let system = try #require(rows.items[1] as? SettingsMenuItem)
        #expect(system.attributedTitle == nil, "an account row keeps its plain title (UI tests find it by title)")
        system.run()
        let add = try #require(rows.items.last as? SettingsMenuItem)
        add.run()
        #expect(chosen == [base.selection])
        #expect(setUp == [.claude])
        #expect(toolbar.chipValue(model).hasPrefix("Claude · System, Model Opus"))
    }

    @Test func theChipsHelpIsTheProblemElseTheSourcesElseTheFullLabelWhenCompact() {
        var input = Self.input
        input.newSessionDefaults = AgentSettings(effort: "high", permissionMode: "manual")
        let model = StatusBarModel(input, now: .now)
        let plain = Self.chipToolbar(Picks(), input: input)
        #expect(plain.chipHelp(model, compact: false).isEmpty)
        #expect(plain.chipHelp(model, compact: true) == "Opus · Plan")
        let sourced = Self.chipToolbar(Picks(), input: input, source: { "\($0)" })
        #expect(sourced.chipHelp(model, compact: false) == "model\neffort\nmode")
        let down = Self.chipToolbar(Picks(), account: SettingsMenuTests.account(
            selection: ProviderAccountChoice(provider: SettingsChipTests.codex.id, accountID: nil), codexAvailable: false))
        #expect(!down.chipHelp(model, compact: false).isEmpty)
        input.agent.modelProblem = AgentModelProblem(model: "opus", source: .agent)
        let refused = StatusBarModel(input, now: .now)
        #expect(Self.chipToolbar(Picks(), input: input).chipHelp(refused, compact: false) == refused.modelProblemNote)
    }
}
#endif
