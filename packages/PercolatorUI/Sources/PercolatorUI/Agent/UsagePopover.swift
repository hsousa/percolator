import PercolatorProtocol
import SwiftUI

/// The usage gauge's popover, after Anthropic's: the session's context (with Compact and Clear, #935, when the surface
/// runs them), a divider, then the plan's limits under a
/// "Plan usage limits · Pro" header with the account at its right, the pace headline (`UsagePace`, #826) and the 5-hour,
/// weekly and per-model items. Each item is a line (the label; the detail and the
/// percent at the right) over a full-width bar; a limit's bar carries a tick where now sits in its window. A window past
/// its reset shows a dash and a tertiary bar with no tick. The footer says when the figures were recorded.
struct UsagePopover: View {
    static let width: CGFloat = 340
    static let verticalPadding: CGFloat = 16
    static let horizontalPadding: CGFloat = 18
    /// Between items in one section, and around the divider.
    static let itemSpacing: CGFloat = 14
    /// The context section's commands: their rules (`ContextMenuModel`) and what they run (each closes the popover).
    struct ContextCommands {
        var menu: ContextMenuModel
        var compact: () -> Void
        var clear: () -> Void
    }

    let model: StatusBarModel
    var context: ContextCommands?
    @State private var confirmsClear = false
    @Environment(\.usageRefresh) private var refreshUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            contextItem
            if let context, context.menu.compact != nil || context.menu.clear != nil {
                commands(context).padding(.top, Spacing.l)
            }
            Divider().padding(.vertical, Self.itemSpacing)
            HStack(spacing: Spacing.m) {
                Text(verbatim: model.limitsHeader)
                Spacer(minLength: Spacing.m)
                Text(verbatim: model.accountName).lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .padding(.bottom, Spacing.l)
            if let headline = model.pace.headline {
                UsagePaceHeadline(headline: headline, id: "usage-pace").padding(.bottom, Spacing.l)
            }
            if model.hasWindows {
                VStack(alignment: .leading, spacing: Self.itemSpacing) {
                    if let row = model.fiveHour { windowItem(row, id: "usage-5h") }
                    if let row = model.sevenDay { windowItem(row, id: "usage-7d") }
                    ForEach(Array(model.modelWeekly.enumerated()), id: \.offset) { index, row in
                        windowItem(row, id: "usage-model-\(index)")
                    }
                }
            } else {
                Text("Usage appears after the first reply", bundle: .module).foregroundStyle(.secondary)
            }
            if let footer = model.footer {
                Text(verbatim: footer).font(.caption).foregroundStyle(.secondary).padding(.top, Spacing.l)
            }
        }
        .font(.body)
        .padding(.vertical, Self.verticalPadding)
        .padding(.horizontal, Self.horizontalPadding)
        .frame(width: Self.width)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("usage-popover")
        .onAppear { if let key = model.usageAccount { refreshUsage(key) } }
    }

    private func commands(_ context: ContextCommands) -> some View {
        HStack(spacing: Spacing.m) {
            if let compact = context.menu.compact {
                Button { context.compact() } label: { Text(verbatim: compact.title) }
                    .disabled(!compact.enabled)
                    .accessibilityIdentifier("status-context-compact")
            }
            if let clear = context.menu.clear {
                Button { confirmsClear = true } label: { Text(verbatim: clear.title) }
                    .disabled(!clear.enabled)
                    .accessibilityIdentifier("status-context-clear")
            }
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
        .confirmationDialog(
            Text("Clear this conversation?", bundle: .module), isPresented: $confirmsClear, titleVisibility: .visible
        ) {
            Button(role: .destructive) { context.clear() } label: { Text(verbatim: context.menu.clear?.title ?? "") }
        } message: {
            Text("The agent forgets the whole conversation so far.", bundle: .module)
        }
    }

    private var contextItem: some View {
        UsageItem(
            title: StatusBarModel.contextTitle, detail: model.contextDetail, percent: model.gaugeText,
            percentStyle: model.contextLevel.percentStyle,
            meter: UsageMeter(
                fraction: model.contextFraction ?? 0, elapsed: nil, fill: model.contextLevel.fillStyle, level: model.contextLevel)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: model.contextAccessibilityLabel))
        .accessibilityValue(Text(verbatim: model.contextSpoken))
        .accessibilityIdentifier("usage-context")
    }

    private func windowItem(_ row: StatusBarModel.WindowRow, id: String) -> some View {
        UsageItem(window: row)
            // A group exposes no AX value to every reader, so the label carries the figures too ("5-hour limit, 21%, …").
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: row.accessibilityLabel))
            .accessibilityValue(Text(verbatim: row.spoken))
            .accessibilityIdentifier(id)
    }
}

/// One popover item: a line (the title; the detail and the percent at the right) over a full-width bar. Shared by the
/// session's `UsagePopover` and the sidebar footer's `AccountUsagePopover`.
struct UsageItem: View {
    /// The percent column's minimum width, so the details line up.
    static let percentWidth: CGFloat = 34

    let title: String
    let detail: String
    let percent: String
    let percentStyle: AnyShapeStyle
    let meter: UsageMeter
    /// A warning glyph after the title (#826: on pace to run out before the reset).
    var atRisk = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A limit window's item: dash and tertiary bar with no tick past its reset.
    init(window row: StatusBarModel.WindowRow) {
        self.init(
            title: row.title, detail: row.resetText, percent: row.percentText,
            percentStyle: row.isPastReset ? AnyShapeStyle(.tertiary) : row.level.percentStyle,
            meter: UsageMeter(
                fraction: row.barFraction, elapsed: row.isPastReset ? nil : row.elapsed,
                fill: row.isPastReset ? AnyShapeStyle(.tertiary) : row.level.fillStyle,
                level: row.isPastReset ? nil : row.level),
            atRisk: row.atRisk)
    }

    init(title: String, detail: String, percent: String, percentStyle: AnyShapeStyle, meter: UsageMeter, atRisk: Bool = false) {
        self.title = title
        self.detail = detail
        self.percent = percent
        self.percentStyle = percentStyle
        self.meter = meter
        self.atRisk = atRisk
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                    Text(verbatim: title).fontWeight(.medium).foregroundStyle(.primary).lineLimit(1)
                    if atRisk {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(StatusBarModel.Level.warning.style)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                Text(verbatim: detail).foregroundStyle(.secondary).lineLimit(1)
                Text(verbatim: percent)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(percentStyle)
                    .frame(minWidth: Self.percentWidth, alignment: .trailing)
            }
            meter
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: meter.shown)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: percent)
    }
}

/// A usage bar: the fill up to `fraction` and, when known, a 2 pt tick at `elapsed` (how much of the window has passed).
/// A new figure animates: width, tick and colour.
struct UsageMeter: View {
    static let height: CGFloat = 6
    static let tickWidth: CGFloat = 2
    /// How far the tick reaches past the bar, above and below.
    static let tickOverhang: CGFloat = 3
    static let tickOpacity: Double = 0.75

    let fraction: Double
    let elapsed: Double?
    let fill: AnyShapeStyle
    /// The level `fill` shows: a style can't be compared, so this is what a colour change animates on.
    var level: StatusBarModel.Level?
    var barHeight: CGFloat = UsageMeter.height
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// What the bar shows, as one comparable value.
    struct Shown: Equatable {
        var fraction: Double
        var elapsed: Double?
        var level: StatusBarModel.Level?
    }

    var shown: Shown { Shown(fraction: fraction, elapsed: elapsed, level: level) }

    var body: some View {
        RoundedRectangle(cornerRadius: barHeight / 2)
            .fill(.quaternary)
            .frame(height: barHeight)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    RoundedRectangle(cornerRadius: barHeight / 2).fill(fill)
                        .frame(width: Self.fillWidth(fraction: fraction, width: proxy.size.width))
                    if let elapsed {
                        RoundedRectangle(cornerRadius: Self.tickWidth / 2)
                            .fill(.primary.opacity(Self.tickOpacity))
                            .frame(width: Self.tickWidth, height: proxy.size.height + 2 * Self.tickOverhang)
                            .offset(x: proxy.size.width * elapsed - Self.tickWidth / 2, y: -Self.tickOverhang)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: shown)
            .accessibilityHidden(true)
    }

    /// The fill's width: `fraction` of `width`, clamped to the track (0 draws no fill).
    nonisolated static func fillWidth(fraction: Double, width: CGFloat) -> CGFloat {
        width * min(1, max(0, fraction))
    }
}

extension StatusBarModel.Level {
    /// The design system's status colour at warning and critical; nil when normal.
    var color: Color? {
        switch self {
        case .normal: nil
        case .warning: .statusWaiting
        case .critical: .statusError
        }
    }

    /// The level's colour for text: `statusWaitingText` at warning (readable in light mode), `statusError` at critical.
    var textColor: Color? {
        switch self {
        case .normal: nil
        case .warning: .statusWaitingText
        case .critical: .statusError
        }
    }

    /// The level's colour, neutral (secondary) when normal: the gauge's ring and figure.
    var style: AnyShapeStyle { color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary) }

    /// A popover percent: primary when normal, else the level's text colour.
    var percentStyle: AnyShapeStyle { textColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary) }

    /// A popover bar's fill: the accent colour when normal, else the level's colour.
    var fillStyle: AnyShapeStyle { AnyShapeStyle(color ?? .accentColor) }
}
