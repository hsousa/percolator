import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The composer bubble's toolbar row between `+` and Stop/Send (#1071): the settings chip (#1072: one menu with the model,
/// effort and permission submenus; iOS: a sheet pushing the same lists, #1077) on the left, live status on the right (`LiveStatus`: running-tasks badge, a critical
/// plan-limit chip, the context gauge with its menu). A pick shows a spinner by the chip while `onPick` runs; `onPick`
/// surfaces a refusal itself (the Mac app puts it in the window's alert). It re-reads the clock every 30 s, so reset times
/// and "updated … ago" stay current. Kept across agents: per-agent state in `state` (#794).
struct ComposerToolbar: View {
    enum Field: Hashable { case model, effort, mode }

    /// The gap between items, wide enough to hold a pick's spinner so it never moves the row.
    static let itemSpacing = Spacing.l

    let input: StatusBarModel.Input
    /// Read here, not by the host (#630): replaces `input.agent.context`, so an `agent.context` tick re-runs only this view.
    var context: (@MainActor () -> ContextUsage?)?
    let onPick: (AgentSettings) async -> Void
    /// The shown agent's pick in flight and popover (kept across agents: no per-agent `.id`, #794).
    let state: StatusBarState
    /// Where each setting's value comes from, as the chip's hover text (New Session, #866); nil: no hover text.
    var source: ((Field) -> String?)?
    /// Running background tasks, read here so a task change re-runs only this view (already gated by `TasksGating`).
    var runningTasks: (@MainActor () -> Int)?
    /// Opens the tasks tab (the badge's click); nil: no badge.
    var onOpenTasks: (() -> Void)?
    /// What the gauge's menu offers and runs (#935); nil: the gauge opens Usage & limits directly.
    var contextActions: ContextActions?
    /// The provider + account row leading the settings menu (New Session; #900 on a running session); nil: none.
    var account: ComposerAccountRow?
    /// A refused pick, for the host that leaves showing it to the toolbar (iOS, whose sheet an alert can't cover).
    var refusal: PickRefusal?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Perf.client.emitEvent(Perf.Name.viewBody, "statusbar")
        let input = input.reading(context: context.map { $0() })
        let running = onOpenTasks == nil ? 0 : runningTasks?() ?? 0
        return TimelineView(.periodic(from: .now, by: 30)) { [input] timeline in
            let model = StatusBarModel(input, now: timeline.date)
            // The first step that fits the row's own width: `ViewThatFits` measures each, so a narrow Mac agent view and
            // an iPhone shrink alike.
            ViewThatFits(in: .horizontal) {
                ForEach(ComposerToolbarLadder.allCases, id: \.self) { step in
                    content(model, LiveStatus(model, runningTasks: running, step: step), step)
                }
            }
        }
        #if os(macOS)
        // Behind the row's leading edge, where the chip is: one anchor for every ladder step.
        .background(alignment: .leading) {
            SettingsMenuPresenter(state: state, request: state.menuRequests) { [input] in
                SettingsMenu.nodes(StatusBarModel(input, now: .now), account: account)
            } perform: { perform($0) }
            .frame(width: 1)
            .accessibilityHidden(true)
        }
        #else
        .modifier(SettingsSheetPresentation(state: state, refusal: refusal) { [input] in
            SettingsSheetModel(StatusBarModel(input, now: .now), account: account)
        } perform: { perform($0) })
        #endif
        .onChange(of: StatusBarStateIdentity(state: state)) { old, _ in old.state.endPresentations() }
        .onDisappear { state.endPresentations() }
    }

    private func content(_ model: StatusBarModel, _ status: LiveStatus, _ step: ComposerToolbarLadder) -> some View {
        let showsChip = showsChip(model)
        return HStack(spacing: Self.itemSpacing) {
            if showsChip {
                chip(model, compact: step.compactsSettings)
                    .overlay(alignment: .leading) { spinner }
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
            if let count = status.tasksBadge, let onOpenTasks {
                TasksBadge(running: count, action: onOpenTasks).transition(.opacity)
            }
            if let chip = status.limitChip { limitChipButton(chip, model).transition(.opacity) }
            if status.showsGauge { usageButton(model, status).transition(.opacity) }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: showsChip)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.chipText(compact: step.compactsSettings))
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: status)
        .font(ComposerMetrics.statusBarFont)
        .foregroundStyle(.secondary)
        .frame(height: ComposerMetrics.statusBarRowHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer-toolbar")
    }

    /// Overlaid in the gap before the chip, so it takes no layout space.
    @ViewBuilder private var spinner: some View {
        if state.pending != nil {
            ProgressView().controlSize(.mini)
                .frame(width: Self.itemSpacing)
                .offset(x: -Self.itemSpacing)
        }
    }

    // MARK: Settings

    /// There is a settings chip (⌘⇧M binds only then).
    var showsSettings: Bool { showsChip(StatusBarModel(input, now: .now)) }

    /// Something to pick: a model, an effort, a mode or an account.
    private func showsChip(_ model: StatusBarModel) -> Bool {
        model.showsModels || model.showsEffort || model.showsModes || account != nil
    }

    /// The chip's hover text: why the model or provider can't run, else where each value comes from (#866), else the
    /// full label while the chip is compact.
    func chipHelp(_ model: StatusBarModel, compact: Bool) -> String {
        if let note = model.modelProblemNote { return note }
        if let reason = accountProblem { return reason }
        let sources = source.map { source in [Field.model, .effort, .mode].compactMap(source) } ?? []
        if !sources.isEmpty { return sources.joined(separator: "\n") }
        return compact ? model.chipText(compact: false) : ""
    }

    /// Why the picked provider can't run here; nil while it can (or without the account row).
    var accountProblem: String? {
        account.flatMap { account in
            account.groups.first { $0.id == account.selection.provider }.flatMap { account.unavailableReason($0) }
        }
    }

    /// The chip's accessibility value: the account (New Session), then every setting.
    func chipValue(_ model: StatusBarModel) -> String {
        let account = self.account.map { SettingsMenu.nodes(model, account: $0).first?.title ?? "" }
        return [account, model.settingsSummary, model.modelProblemNote ?? accountProblem]
            .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Runs what a menu entry does.
    func perform(_ action: SettingsMenuNode.Action) {
        switch action {
        case let .pick(field, settings): state.run(field, settings, onPick)
        case let .account(choice): account?.onSelect(choice)
        case let .setUp(provider): account?.onSetUp?(provider)
        }
    }

    /// ⇧⇥ (#1072): moves to the next safe mode. False with no mode to go to (the key keeps its usual meaning); while a
    /// pick is in flight the key is taken and does nothing.
    func cycleMode() -> Bool {
        let model = StatusBarModel(input, now: .now)
        guard var next = model.nextCycledMode else { return false }
        guard state.pending == nil else { return true }
        // The last step was stored but never took hold (the agent refused it): go on from there.
        if let last = state.lastCycle, last.from == model.checkedMode, last.to == next,
           input.agent.settings?.permissionMode == next {
            next = model.nextCycledMode(after: next) ?? next
        }
        state.lastCycle = (model.checkedMode, next)
        state.run(.mode, model.pickMode(next), onPick)
        return true
    }

    private func chip(_ model: StatusBarModel, compact: Bool) -> some View {
        let label = SettingsChipLabel(
            text: model.chipText(compact: compact), icon: ProviderIcon.icon(for: input.provider),
            warning: model.modelProblemNote != nil || accountProblem != nil, symbol: compact ? model.chipGlyph : nil)
        #if os(macOS)
        // The menu is AppKit's (`SettingsMenuPresenter`, behind the row): SwiftUI can't open a `Menu` for ⌘⇧M.
        let control = Button { state.requestMenu() } label: { label }
            .buttonStyle(.plain)
        #else
        let control = Button { state.openSettingsSheet() } label: { label }
            .buttonStyle(.plain)
        #endif
        return control
            .fixedSize()
            .disabled(state.pending != nil)
            .help(chipHelp(model, compact: compact))
            .accessibilityLabel(Text(verbatim: model.chipText(compact: false)))
            .accessibilityValue(Text(verbatim: chipValue(model)))
            .accessibilityIdentifier("composer-settings")
    }

    // MARK: Usage

    /// A critical plan limit's chip (#936; a warning one merges into the gauge): glyph + capsule carry the level without
    /// colour; a click opens Usage & limits.
    private func limitChipButton(_ chip: StatusBarModel.LimitChip, _ model: StatusBarModel) -> some View {
        @Bindable var state = state
        return Button { state.showsUsage = true } label: {
            HStack(spacing: Spacing.xs) {
                Image(systemName: "exclamationmark.triangle.fill").imageScale(.small).accessibilityHidden(true)
                Text(verbatim: chip.shortText).monospacedDigit().lineLimit(1)
                    .contentTransition(.numericText())
            }
            .foregroundStyle(chip.level.style)
            .statusCapsule(AnyShapeStyle(chip.level.style.opacity(0.15)))
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .help(chip.text)
        .accessibilityLabel(Text(verbatim: chip.spoken))
        .accessibilityIdentifier("status-limit")
        .popover(isPresented: $state.showsUsage, arrowEdge: .top) { UsagePopover(model: model) }
    }

    private func usageButton(_ model: StatusBarModel, _ status: LiveStatus) -> some View {
        @Bindable var state = state
        let menu = contextActions.map { $0.menu(header: model.gaugeHeader) }
        return Menu {
            if let menu {
                Text(verbatim: menu.header)
                if let compact = menu.compact {
                    Button { contextActions?.compact() } label: { Text(verbatim: compact.title) }
                        .disabled(!compact.enabled).accessibilityIdentifier("status-context-compact")
                }
                if let clear = menu.clear {
                    Button { state.confirmsClear = true } label: { Text(verbatim: clear.title) }
                        .disabled(!clear.enabled).accessibilityIdentifier("status-context-clear")
                }
                Divider()
            }
            Button { state.showsUsage = true } label: { Text("Usage & limits…", bundle: .module) }
                .accessibilityIdentifier("status-context-usage")
        } label: {
            GaugeMenuLabel(status: status, fraction: model.contextFraction ?? 0)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(model.gaugeHeader)
        .accessibilityLabel(Text("Context", bundle: .module))
        .accessibilityValue(Text(verbatim: status.spoken))
        .accessibilityIdentifier("status-usage")
        // With the limit chip showing, the popover anchors on the chip (the click that opens it).
        .popover(isPresented: status.limitChip == nil ? $state.showsUsage : .constant(false), arrowEdge: .top) {
            UsagePopover(model: model)
        }
        .confirmationDialog(
            Text("Clear this conversation?", bundle: .module), isPresented: $state.confirmsClear, titleVisibility: .visible
        ) {
            Button(role: .destructive) { contextActions?.clear() } label: {
                Text(verbatim: menu?.clear?.title ?? "")
            }
        } message: {
            Text("The agent forgets the whole conversation so far.", bundle: .module)
        }
    }
}

/// The running background tasks' count badge (#1071): a click opens the tasks tab.
struct TasksBadge: View {
    let running: Int
    let action: () -> Void

    var body: some View {
        let label = String(localized: "\(running) running", bundle: #bundle)
        Button(action: action) {
            HStack(spacing: Spacing.xs) {
                Image(systemName: "list.bullet.rectangle").imageScale(.small).accessibilityHidden(true)
                Text(verbatim: "\(running)").monospacedDigit().contentTransition(.numericText())
            }
            .font(ComposerMetrics.statusBarFont)
            .statusCapsule(AnyShapeStyle(Color.accentColor.opacity(0.15)))
            .contentShape(Capsule().inset(by: -Spacing.xs))
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .fixedSize()
        .help(Text("Background tasks: \(label)", bundle: .module))
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityIdentifier("tasks-chip")
    }
}

/// The gauge's label (`LiveStatus`): ring, the figure and "Compact" past normal, a merged warning limit. A macOS `Menu`
/// label keeps only text and SF Symbol images, so a drawn ring and a capsule background vanish (#947): `GaugeMenuLabel`
/// hands the menu this view rendered as an image.
struct GaugeLabel: View {
    let status: LiveStatus
    /// Context used (0...1), the ring's fill.
    let fraction: Double

    var body: some View {
        HStack(spacing: Spacing.xs) {
            if status.showsRing { UsageRing(fraction: fraction, level: status.level) }
            if let figure = status.figure {
                Text(verbatim: figure).monospacedDigit().fontWeight(.medium).foregroundStyle(status.level.style)
            }
            if status.showsCompact {
                Text("Compact", bundle: .module).fontWeight(.medium).foregroundStyle(status.level.style)
            }
            if let limit = status.mergedLimit {
                Image(systemName: "exclamationmark.triangle.fill").imageScale(.small)
                    .foregroundStyle(StatusBarModel.Level.warning.style)
                Text(verbatim: limit).monospacedDigit().fontWeight(.medium).foregroundStyle(StatusBarModel.Level.warning.style)
            }
        }
        .font(ComposerMetrics.statusBarFont)
        .statusCapsule(fill, padding: status.level == .normal && status.mergedLimit == nil ? 0 : Spacing.m)
    }

    private var fill: AnyShapeStyle {
        if status.level != .normal { return AnyShapeStyle(status.level.style.opacity(0.15)) }
        if status.mergedLimit != nil { return AnyShapeStyle(StatusBarModel.Level.warning.style.opacity(0.1)) }
        return AnyShapeStyle(.clear)
    }
}

/// What the `Menu` shows for the gauge: the label itself on iOS, an image of it on macOS (see `GaugeLabel`).
struct GaugeMenuLabel: View {
    let status: LiveStatus
    let fraction: Double
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        #if os(macOS)
        if let image = Self.image(status: status, fraction: fraction, scheme: colorScheme, scale: displayScale) {
            Image(nsImage: image)
        } else {
            GaugeLabel(status: status, fraction: fraction)
        }
        #else
        GaugeLabel(status: status, fraction: fraction)
        #endif
    }

    #if os(macOS)
    /// The label drawn with `scheme`'s colours (nil: nothing to draw).
    @MainActor static func image(status: LiveStatus, fraction: Double, scheme: ColorScheme, scale: CGFloat) -> NSImage? {
        let renderer = ImageRenderer(content: GaugeLabel(status: status, fraction: fraction).environment(\.colorScheme, scheme))
        renderer.scale = scale
        return renderer.nsImage
    }
    #endif
}

/// What the gauge's menu needs from the surface (#935): the facts its rules read and the two commands. A failure of
/// either goes to the surface's toast, never the composer's notice.
struct ContextActions {
    var providerListsCommands: Bool
    var known: [String]
    var canClear: Bool
    var disabled: ComposerDisabledReason?
    var isTurnActive: Bool
    var compact: () -> Void
    var clear: () -> Void

    /// Everything but the commands: what the menu's rules read (`ComposerToolbar`'s equality).
    var facts: Facts {
        Facts(providerListsCommands: providerListsCommands, known: known, canClear: canClear, disabled: disabled, isTurnActive: isTurnActive)
    }

    struct Facts: Equatable {
        var providerListsCommands: Bool
        var known: [String]
        var canClear: Bool
        var disabled: ComposerDisabledReason?
        var isTurnActive: Bool
    }

    func menu(header: String) -> ContextMenuModel {
        .make(header: header, providerListsCommands: providerListsCommands, known: known, canClear: canClear,
              disabled: disabled, isTurnActive: isTurnActive)
    }
}

/// The toolbar row's per-agent state (ADR 0016, #794), held by `AgentSurfaceState`: one toolbar is kept across agents.
/// A pick in flight is its agent's wherever it lands.
@MainActor @Observable final class StatusBarState {
    /// The field whose pick is in flight: the chip shows a spinner and is disabled.
    private(set) var pending: ComposerToolbar.Field?
    /// The mode ⇧⇥ last moved from and to.
    @ObservationIgnored var lastCycle: (from: String?, to: String)?
    /// How many times the settings menu was asked to open (a click on the chip, ⌘⇧M): the Mac presenter pops it.
    private(set) var menuRequests = 0
    var showsUsage = false
    /// The iOS settings sheet is asked for (#1077).
    var showsSettingsSheet = false
    /// The sheet is on screen, its dismissal included.
    private(set) var settingsSheetOnScreen = false
    @ObservationIgnored private var afterSettingsSheet: (@MainActor () -> Void)?
    /// Clear's confirmation is showing (#935).
    var confirmsClear = false

    /// Opens the settings menu (iOS: the sheet; a click, ⌘⇧M); nothing while a pick is in flight (the chip is disabled).
    func requestMenu() {
        guard pending == nil else { return }
        #if os(macOS)
        menuRequests += 1
        #else
        openSettingsSheet()
        #endif
    }

    /// Opens the settings sheet; nothing while a pick is in flight (the chip is disabled).
    func openSettingsSheet() {
        guard pending == nil else { return }
        showsSettingsSheet = true
    }

    func settingsSheetAppeared() { settingsSheetOnScreen = true }
    func settingsSheetDismissed() {
        settingsSheetOnScreen = false
        let then = afterSettingsSheet
        afterSettingsSheet = nil
        then?()
    }
    /// Closes the sheet, then runs `then` once it is gone: nothing presents while it dismisses.
    func closeSettingsSheet(then: @escaping @MainActor () -> Void) {
        afterSettingsSheet = then
        showsSettingsSheet = false
    }
    /// A refused pick closes the sheet so its alert can show.
    func refusalArrived() { showsSettingsSheet = false }
    /// An alert can't present over the sheet: only once it is off screen.
    func showsRefusal(_ hasRefusal: Bool) -> Bool { hasRefusal && !settingsSheetOnScreen }

    func run(_ field: ComposerToolbar.Field, _ pick: AgentSettings, _ onPick: @escaping (AgentSettings) async -> Void) {
        pending = field
        Task {
            await onPick(pick)
            pending = nil
        }
    }

    /// The usage popover and the settings sheet belong to the toolbar showing this agent: they end when the toolbar stops
    /// showing it, so they never reopen on their own when the agent shows again.
    func endPresentations() {
        showsUsage = false
        confirmsClear = false
        showsSettingsSheet = false
        settingsSheetOnScreen = false
        afterSettingsSheet = nil
    }
}

/// Changes when the toolbar is handed another agent's state.
struct StatusBarStateIdentity: Equatable {
    let state: StatusBarState
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.state === rhs.state }
}

/// The gauge's ring: context used, in the level's colour (the track takes it too once usage warns).
struct UsageRing: View {
    static let size: CGFloat = 14
    static let lineWidth: CGFloat = 2.5

    let fraction: Double
    let level: StatusBarModel.Level

    var body: some View {
        ZStack {
            // Inset by half the line so the stroke stays inside the frame (the menu's rendered image clips at it).
            Circle().inset(by: Self.lineWidth / 2).stroke(level == .normal ? AnyShapeStyle(.quaternary) : AnyShapeStyle(level.style.opacity(0.35)), lineWidth: Self.lineWidth)
            Circle().inset(by: Self.lineWidth / 2)
                .trim(from: 0, to: min(1, max(0, fraction)))
                .stroke(level == .normal ? AnyShapeStyle(.primary) : AnyShapeStyle(level.style), style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: Self.size, height: Self.size)
        .accessibilityHidden(true)
    }
}

/// The settings chip's label (#1072): the provider's mark, the text in primary and a secondary chevron, in a capsule. The
/// project tint never colours it. Its explicit styles would override the control's disabled dimming, so it reads
/// `isEnabled` and steps both down a level while disabled (a pick in flight).
struct SettingsChipLabel: View {
    /// A hierarchical level, so the styles are checkable in tests.
    enum Emphasis: Equatable { case primary, secondary, tertiary, quaternary }

    let text: String
    /// The provider's mark; nil draws none.
    var icon: ProviderIcon?
    /// The error tone (#814: the provider refused the model it names, or can't run here).
    var warning = false
    /// The non-default mode's glyph, after the text (the compact toolbar, #1071).
    var symbol: String?
    @Environment(\.isEnabled) private var isEnabled

    /// The text's and the chevron's levels: primary and secondary, or tertiary and quaternary while disabled.
    nonisolated static func emphasis(enabled: Bool) -> (text: Emphasis, chevron: Emphasis) {
        enabled ? (.primary, .secondary) : (.tertiary, .quaternary)
    }

    var body: some View {
        let emphasis = Self.emphasis(enabled: isEnabled)
        let tone = warning && isEnabled ? AnyShapeStyle(.statusError) : AnyShapeStyle(emphasis.text.style)
        HStack(spacing: Spacing.xs) {
            if warning, isEnabled {
                Image(systemName: "exclamationmark.triangle.fill").imageScale(.small).foregroundStyle(tone).accessibilityHidden(true)
            } else if let icon {
                ProviderMark(icon: icon).foregroundStyle(tone)
            }
            Text(verbatim: text).foregroundStyle(tone).lineLimit(1).contentTransition(.opacity)
            if let symbol {
                Image(systemName: symbol).imageScale(.small).foregroundStyle(tone).accessibilityHidden(true)
            }
            Image(systemName: "chevron.down")
                .imageScale(.small)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(emphasis.chevron.style)
                .accessibilityHidden(true)
        }
        .statusCapsule(AnyShapeStyle(.quaternary.opacity(0.5)))
        .contentShape(.capsule)
    }
}

extension SettingsChipLabel.Emphasis {
    var style: HierarchicalShapeStyle {
        switch self {
        case .primary: .primary
        case .secondary: .secondary
        case .tertiary: .tertiary
        case .quaternary: .quaternary
        }
    }
}

extension View {
    /// The toolbar's one capsule: same height, side padding and weight for everything drawn in one.
    func statusCapsule(_ fill: AnyShapeStyle, padding: CGFloat = Spacing.m) -> some View {
        fontWeight(.medium)
            .padding(.horizontal, padding)
            .frame(height: ComposerMetrics.statusBarCapsuleHeight)
            .background(fill, in: .capsule)
    }
}

/// Inside the composer the toolbar is rebuilt on every keystroke: equal by what it shows (input, the agent's state, which
/// readers and actions exist, the gauge menu's facts, the account menu), never by its closures, which never compare equal.
/// The composer draws it `.equatable()`, so its body re-runs only when one of those changes.
extension ComposerToolbar: @MainActor Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.input == rhs.input && lhs.state === rhs.state
            && (lhs.context == nil) == (rhs.context == nil) && (lhs.source == nil) == (rhs.source == nil)
            && (lhs.runningTasks == nil) == (rhs.runningTasks == nil) && (lhs.onOpenTasks == nil) == (rhs.onOpenTasks == nil)
            && lhs.contextActions?.facts == rhs.contextActions?.facts && lhs.account?.shown == rhs.account?.shown
            && lhs.refusal?.message == rhs.refusal?.message
    }
}
