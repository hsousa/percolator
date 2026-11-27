import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Under the composer: the model, effort and permission mode menus on the left; live status on the right: queue text,
/// background-tasks chip, usage gauge (opening `UsagePopover`) in the trailing corner (#933). A pick shows a spinner by its menu while
/// `onPick` runs; `onPick` surfaces a refusal itself (the Mac app puts it in the window's alert). It re-reads the
/// clock every 30 s, so reset times, elapsed ticks and "updated … ago" stay current.
struct StatusBar: View {
    enum Field: Hashable { case model, effort, mode }

    /// The gap between items, wide enough to hold a pick's spinner so it never moves the bar.
    static let itemSpacing = Spacing.l
    /// Under the bar, to the window's edge (more than the composer's gap above it, #947).
    static let bottomGap = ComposerMetrics.gapBelowBar

    let input: StatusBarModel.Input
    /// Read here, not by the host: replaces `input.slot`, so a machine-wide queue push re-runs only this view.
    var slot: (@MainActor () -> SlotStatus?)?
    /// Read here too (#630): replaces `input.agent.context`, so an `agent.context` tick re-runs only this view.
    var context: (@MainActor () -> ContextUsage?)?
    let onPick: (AgentSettings) async -> Void
    /// The shown agent's pick in flight and popover (kept across agents: no per-agent `.id`, #794).
    let state: StatusBarState
    /// Where each menu's value comes from, as its hover text (New Session, #866); nil: no hover text.
    var source: ((Field) -> String?)?
    /// The background-tasks chip (#363), between the queue text and the gauge.
    var tasksChip: AgentTasksChip?
    /// What the gauge's menu offers and runs (#935); nil: the gauge opens Usage & limits directly.
    var contextActions: ContextActions?
    /// The provider + account menu leading the bar (New Session); nil: none.
    var account: ProviderAccountPicker?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pending: Field? { state.pending }

    var body: some View {
        Perf.client.emitEvent(Perf.Name.viewBody, "statusbar")
        let input = input.reading(slot: slot.map { $0() }, context: context.map { $0() })
        return TimelineView(.periodic(from: .now, by: 30)) { [input] context in
            let model = StatusBarModel(input, now: context.date)
            // The first step that fits the bar's own width (#937): `ViewThatFits` measures each, so a narrow Mac agent
            // view and an iPhone shrink alike.
            ViewThatFits(in: .horizontal) {
                content(model, .full)
                content(model, .shortGauge)
                content(model, .tasksCount)
                content(model, .mergedSettings)
                content(model, .queueIcon)
            }
        }
        .onChange(of: StatusBarStateIdentity(state: state)) { old, _ in old.state.endPresentations() }
        .onDisappear { state.endPresentations() }
    }

    private func content(_ model: StatusBarModel, _ step: StatusBarLadder) -> some View {
        HStack(spacing: Self.itemSpacing) {
            if let account { account.statusBarStyle() }
            if model.showsModels {
                modelMenu(model, merged: step.mergesSettings && model.showsEffort)
                    .overlay(alignment: .leading) { spinner(.model, alsoFor: step.mergesSettings ? .effort : nil) }
                    .transition(.opacity)
            }
            if model.showsEffort && !step.mergesSettings {
                effortMenu(model).overlay(alignment: .leading) { spinner(.effort) }
                    .transition(.opacity)
            }
            if model.showsModes {
                modeMenu(model).overlay(alignment: .leading) { spinner(.mode) }
                    .transition(.opacity)
            }
            Spacer(minLength: Spacing.m)
            // Live status, outermost first: the ticking queue text never shifts the clickable chip or the gauge.
            if let slot = model.slotText { slotItem(slot, asIcon: step.showsQueueAsIcon).transition(.opacity) }
            if let tasksChip { tasksChip.compacted(step.showsTasksCountOnly) }
            if let chip = model.limitChip {
                limitChipButton(chip, model, short: step.showsTasksCountOnly).transition(.opacity)
            }
            if model.showsUsage { usageButton(model, short: step.dropsGaugeWindow).transition(.opacity) }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.showsModes)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.showsUsage)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.showsModels)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.showsEffort)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.slotText == nil)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.limitChip)
        .font(ComposerMetrics.statusBarFont)
        .foregroundStyle(.secondary)
        .frame(height: ComposerMetrics.statusBarRowHeight)
        .padding(.horizontal, Spacing.xl)
        .padding(.bottom, Self.bottomGap)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("status-bar")
    }

    /// The queue text, or its icon on the narrowest bar: the time stays in the tooltip and the accessibility value.
    @ViewBuilder
    private func slotItem(_ slot: String, asIcon: Bool) -> some View {
        if asIcon {
            Image(systemName: "hourglass")
                .help(slot)
                .accessibilityElement()
                .accessibilityLabel(Text("Queue", bundle: .module))
                .accessibilityValue(Text(verbatim: slot))
                .accessibilityIdentifier("status-slot")
        } else {
            Text(verbatim: slot)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
                .help(slot)
                .accessibilityIdentifier("status-slot")
        }
    }

    /// Overlaid in the gap before its menu (the mode menu's sits in the bar's inset), so it takes no layout space.
    @ViewBuilder
    private func spinner(_ field: Field, alsoFor other: Field? = nil) -> some View {
        if pending == field || (other != nil && pending == other) {
            ProgressView().controlSize(.mini)
                .frame(width: Self.itemSpacing)
                .offset(x: -Self.itemSpacing)
        }
    }

    // MARK: Menus

    private func modeMenu(_ model: StatusBarModel) -> some View {
        Menu {
            ForEach(model.modes, id: \.self) { mode in
                item(isOn: model.checkedMode == mode, id: "status-mode-\(mode)", field: .mode, pick: model.pickMode(mode)) {
                    Text(verbatim: model.label(forMode: mode))
                }
            }
        } label: {
            StatusMenuLabel(text: model.modeLabel)
        }
        .statusMenu(disabled: pending != nil)
        .help(source?(.mode) ?? "")
        .accessibilityIdentifier("status-mode")
    }

    /// `merged` (#937): effort joins the menu as a submenu and the label names both; the ids stay.
    private func modelMenu(_ model: StatusBarModel, merged: Bool = false) -> some View {
        Menu {
            if let note = model.modelProblemNote {
                Text(verbatim: note).accessibilityIdentifier("status-model-problem")
                Divider()
            }
            ForEach(model.primaryModels, id: \.value) { modelItem($0, model) }
            if !model.otherModels.isEmpty {
                Divider()
                Menu {
                    ForEach(model.otherModels, id: \.value) { modelItem($0, model) }
                } label: {
                    Text("Other models", bundle: .module)
                }
                .accessibilityIdentifier("status-model-other")
            }
            if merged {
                Divider()
                Menu {
                    effortItems(model)
                } label: {
                    Text("Effort", bundle: .module)
                }
                .accessibilityIdentifier("status-effort")
            }
        } label: {
            StatusMenuLabel(text: merged ? model.mergedSettingsLabel : model.modelLabel, warning: model.modelProblemNote != nil)
        }
        .statusMenu(disabled: pending != nil)
        .help(model.modelProblemNote ?? source?(.model) ?? "")
        .accessibilityIdentifier("status-model")
    }

    private func modelItem(_ entry: ModelInfo, _ model: StatusBarModel) -> some View {
        item(
            isOn: model.checkedModel == entry.value, id: StatusBarModel.modelItemID(entry.value), field: .model,
            pick: model.pickModel(entry.value)
        ) {
            Text(verbatim: entry.displayName)
            if let description = entry.description { Text(verbatim: description) }
        }
    }

    private func effortMenu(_ model: StatusBarModel) -> some View {
        Menu {
            effortItems(model)
        } label: {
            StatusMenuLabel(text: model.effortLabel)
        }
        .statusMenu(disabled: pending != nil)
        .help(source?(.effort) ?? "")
        .accessibilityIdentifier("status-effort")
    }

    private func effortItems(_ model: StatusBarModel) -> some View {
        ForEach(model.effortLevels, id: \.self) { level in
            item(isOn: model.checkedEffort == level, id: "status-effort-\(level)", field: .effort, pick: model.pickEffort(level)) {
                Text(verbatim: StatusBarModel.effortLabel(level))
            }
        }
    }

    /// A checkable menu item; choosing the checked one picks it again (the daemon treats it as a no-op).
    private func item(
        isOn: Bool, id: String, field: Field, pick: AgentSettings, @ViewBuilder label: () -> some View
    ) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in run(field, pick) }), label: label)
            .accessibilityIdentifier(id)
    }

    private func run(_ field: Field, _ pick: AgentSettings) { state.run(field, pick, onPick) }

    // MARK: Usage

    /// The plan-limit chip (#936): glyph + capsule carry the level without colour; a click opens Usage & limits.
    private func limitChipButton(_ chip: StatusBarModel.LimitChip, _ model: StatusBarModel, short: Bool) -> some View {
        @Bindable var state = state
        return Button { state.showsUsage = true } label: {
            HStack(spacing: Spacing.xs) {
                Image(systemName: "exclamationmark.triangle.fill").imageScale(.small).accessibilityHidden(true)
                Text(verbatim: short ? chip.shortText : chip.text).monospacedDigit().lineLimit(1)
                    .contentTransition(.numericText())
            }
            .foregroundStyle(chip.level.style)
            .statusCapsule(AnyShapeStyle(chip.level.style.opacity(chip.level == .critical ? 0.15 : 0.1)))
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .accessibilityLabel(Text(verbatim: chip.spoken))
        .accessibilityIdentifier("status-limit")
        .popover(isPresented: $state.showsUsage, arrowEdge: .top) { UsagePopover(model: model) }
    }

    private func usageButton(_ model: StatusBarModel, short: Bool) -> some View {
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
            GaugeMenuLabel(model: model, short: short)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(Text("Context", bundle: .module))
        .accessibilityValue(Text(verbatim: model.gaugeSpoken))
        .accessibilityIdentifier("status-usage")
        // With the limit chip showing, the popover anchors on the chip (the click that opens it).
        .popover(isPresented: model.limitChip == nil ? $state.showsUsage : .constant(false), arrowEdge: .top) {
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

/// The gauge's label: ring, level glyph, figure and (critical) the Compact capsule. A macOS `Menu` label keeps only text
/// and SF Symbol images, so a drawn ring and a capsule background vanish (#947): `GaugeMenuLabel` hands the menu this
/// view rendered as an image.
struct GaugeLabel: View {
    let model: StatusBarModel
    let short: Bool

    var body: some View {
        HStack(spacing: Spacing.xs) {
            UsageRing(fraction: model.contextFraction ?? 0, level: model.level)
            if model.level != .normal {
                Image(systemName: "exclamationmark.triangle.fill").imageScale(.small).foregroundStyle(model.level.style)
            }
            Text(verbatim: short ? model.gaugeShortFigure : model.gaugeFigure).monospacedDigit()
                .fontWeight(model.level == .normal ? .regular : .medium)
                .foregroundStyle(model.level == .normal ? AnyShapeStyle(.primary) : model.level.style)
            if model.level == .critical {
                Text("Compact", bundle: .module).fontWeight(.medium).foregroundStyle(model.level.style)
            }
        }
        .font(ComposerMetrics.statusBarFont)
        .statusCapsule(
            model.level == .critical ? AnyShapeStyle(model.level.style.opacity(0.15)) : AnyShapeStyle(.clear),
            padding: model.level == .critical ? Spacing.m : 0)
    }
}

/// What the `Menu` shows for the gauge: the label itself on iOS, an image of it on macOS (see `GaugeLabel`).
struct GaugeMenuLabel: View {
    let model: StatusBarModel
    let short: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        #if os(macOS)
        if let image = Self.image(model: model, short: short, scheme: colorScheme, scale: displayScale) {
            Image(nsImage: image)
        } else {
            GaugeLabel(model: model, short: short)
        }
        #else
        GaugeLabel(model: model, short: short)
        #endif
    }

    #if os(macOS)
    /// The label drawn with `scheme`'s colours (nil: nothing to draw).
    @MainActor static func image(model: StatusBarModel, short: Bool, scheme: ColorScheme, scale: CGFloat) -> NSImage? {
        let renderer = ImageRenderer(content: GaugeLabel(model: model, short: short).environment(\.colorScheme, scheme))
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

    func menu(header: String) -> ContextMenuModel {
        .make(header: header, providerListsCommands: providerListsCommands, known: known, canClear: canClear,
              disabled: disabled, isTurnActive: isTurnActive)
    }
}

/// The status bar's per-agent state (ADR 0016, #794), held by `AgentSurfaceState`: one status bar, and its menus' AppKit
/// pop-up buttons, is kept across agents. A pick in flight is its agent's wherever it lands.
@MainActor @Observable final class StatusBarState {
    /// The field whose pick is in flight: its spinner shows and every menu is disabled.
    private(set) var pending: StatusBar.Field?
    var showsUsage = false
    /// Clear's confirmation is showing (#935).
    var confirmsClear = false

    func run(_ field: StatusBar.Field, _ pick: AgentSettings, _ onPick: @escaping (AgentSettings) async -> Void) {
        pending = field
        Task {
            await onPick(pick)
            pending = nil
        }
    }

    /// The usage popover belongs to the bar showing this agent: it ends when the bar stops showing it, so it never
    /// reopens on its own when the agent shows again.
    func endPresentations() {
        showsUsage = false
        confirmsClear = false
    }
}

/// Changes when the bar is handed another agent's state.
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

/// A status menu's label: the value in primary text and a secondary chevron. The project tint never colours it. Its
/// explicit styles would override the control's disabled dimming, so it reads `isEnabled` (a disabled `Menu` passes it
/// down to its label) and steps both down a level while disabled (a pick in flight).
struct StatusMenuLabel: View {
    /// A hierarchical level, so the styles are checkable in tests.
    enum Emphasis: Equatable { case primary, secondary, tertiary, quaternary }

    let text: String
    /// The error tone (#814: the provider refused the model it names).
    var warning = false
    @Environment(\.isEnabled) private var isEnabled

    /// The text's and the chevron's levels: primary and secondary, or tertiary and quaternary while disabled.
    nonisolated static func emphasis(enabled: Bool) -> (text: Emphasis, chevron: Emphasis) {
        enabled ? (.primary, .secondary) : (.tertiary, .quaternary)
    }

    var body: some View {
        let emphasis = Self.emphasis(enabled: isEnabled)
        HStack(spacing: Spacing.xs) {
            if warning, isEnabled {
                Image(systemName: "exclamationmark.triangle.fill").imageScale(.small).foregroundStyle(.statusError).accessibilityHidden(true)
                Text(verbatim: text).foregroundStyle(.statusError)
            } else {
                Text(verbatim: text).foregroundStyle(emphasis.text.style)
            }
            Image(systemName: "chevron.down")
                .imageScale(.small)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(emphasis.chevron.style)
                .accessibilityHidden(true)
        }
    }
}

extension StatusMenuLabel.Emphasis {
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
    /// The bar's one capsule: same height, side padding and weight for everything drawn in one.
    func statusCapsule(_ fill: AnyShapeStyle, padding: CGFloat = Spacing.m) -> some View {
        fontWeight(.medium)
            .padding(.horizontal, padding)
            .frame(height: ComposerMetrics.statusBarCapsuleHeight)
            .background(fill, in: .capsule)
    }
}

private extension View {
    /// A compact, borderless menu that sizes to its label, with its own chevron (`StatusMenuLabel`) rather than the
    /// system indicator, which takes the tint.
    func statusMenu(disabled: Bool) -> some View {
        menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .tint(.primary)
            .fixedSize()
            .disabled(disabled)
    }
}
