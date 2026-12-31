import PercolatorClient
import PercolatorProtocol
import SwiftUI

extension PanelTint {
    /// The colours of a role, else a tint, else neutral (a role wins where both are allowed).
    static func colors(role: PanelRole?, tint: String?) -> Colors {
        colors(hex: role.flatMap { PanelTint.Role(rawValue: $0.rawValue)?.hex } ?? tint)
    }
}

/// An action waiting for its native confirmation.
struct PanelPendingAction: Identifiable {
    let id: String
    let action: PanelAction
    let rows: [String]?
    let confirm: PanelConfirm
}

/// A detail waiting to close until the person says what happens to its form's typed values.
struct PanelDiscard {
    let id: String
    let form: PanelForm
    let dismiss: () -> Void
}

/// Runs a panel's actions for its views: straight away, or after the native confirmation the action asks for (spec
/// "Actions"). Every call is a person's click.
@MainActor @Observable
final class PanelActionRunner {
    let model: PanelTabModel
    var pending: PanelPendingAction?
    var discarding: PanelDiscard?
    /// A detail's sheet is up (#1587).
    private(set) var detailSheetShown = false
    @ObservationIgnored private var closeDetailSheet: (() -> Void)?
    /// What waits for the detail's sheet to go, in order.
    @ObservationIgnored private var afterDetailSheet: [() -> Void] = []
    /// Touch edit mode (#1422): a multi-selection list's taps select instead of acting. Client-only.
    private(set) var selecting = false

    /// This window's copy/show/Add Project (`\.panelHostActions`), set by `PanelTabView`.
    @ObservationIgnored private(set) var effects: PanelHostEffects?

    init(model: PanelTabModel) { self.model = model }

    /// Copy and show go to this window: on appearing, and before each of its clicks (the model is shared by windows).
    func claim(_ actions: PanelHostActions?) {
        effects = actions.map { PanelHostEffects($0.outsideDetailSheet(of: self)) }
        model.effects = effects
    }

    private func claimModel() {
        guard let effects else { return }
        // A click or activation here: a disappear before it was a stray one (#1280).
        effects.hasLeft = false
        model.effects = effects
    }

    /// This window became active (the person is about to click in it): its clicks' effects come here.
    func activated() { claimModel() }

    /// This window stops showing the tab: its effects no longer take other windows' clicks.
    func release() {
        effects?.hasLeft = true
        if let effects, model.effects === effects { model.effects = nil }
    }

    /// Closes the detail of `id`, asking first when its form holds typed values.
    func closeDetail(_ id: String, dismiss: @escaping () -> Void) {
        switch model.detailClosing(of: id) {
        case .now: dismiss()
        case .asks(let form): discarding = PanelDiscard(id: id, form: form, dismiss: dismiss)
        case .waits: break
        }
    }

    func discard(_ asked: PanelDiscard) {
        discarding = nil
        model.cancel(asked.form)
        // Another item may be selected by now.
        if model.selection == [asked.id] { asked.dismiss() }
    }

    func detailSheetOpened(close: @escaping () -> Void) {
        detailSheetShown = true
        closeDetailSheet = close
    }

    func detailSheetClosed() {
        detailSheetShown = false
        closeDetailSheet = nil
        let waiting = afterDetailSheet
        afterDetailSheet = []
        for action in waiting { action() }
    }

    /// Runs what the app shows itself (a session, its own sheet) once no detail's sheet is in the way.
    func outsideDetailSheet(_ action: @escaping () -> Void) {
        guard detailSheetShown, let closeDetailSheet else { return action() }
        afterDetailSheet.append(action)
        closeDetailSheet()
    }

    /// Select (the ⋯ menu): edit mode from an empty selection, so no row's detail opens.
    func startSelecting() {
        model.select([])
        selecting = true
    }

    /// Done, or a toolbar button that acted on the selection: edit mode ends and the selection clears.
    func endSelecting() {
        selecting = false
        model.select([])
    }

    /// A link clicked in a detail's Markdown (#1659).
    func openLink(_ url: URL) {
        outsideDetailSheet { [weak self] in
            self?.claimModel()
            self?.model.openLink(url)
        }
    }

    /// The sheet waits for the answer, even when the submit's own verb opens a tab: a failure keeps it and what was typed.
    func submit(_ form: PanelForm) {
        claimModel()
        model.submit(form)
    }

    func perform(_ action: PanelAction, id: String, rows: [String]?) {
        guard action.disabled != true, !model.isBusy(id) else { return }
        claimModel()
        if let confirm = action.confirm {
            pending = PanelPendingAction(id: id, action: action, rows: rows, confirm: confirm)
        } else {
            run(action, id: id, rows: rows)
        }
    }

    /// One that opens a tab runs once the detail's sheet is gone: the tab would open under it. For any other the answer says
    /// whether one opened (`PanelHostActions.showOpened`).
    private func run(_ action: PanelAction, id: String, rows: [String]?) {
        guard PanelListRules.opensTab(action) else { return model.run(action, id: id, rows: rows) }
        outsideDetailSheet { [weak self] in
            self?.claimModel()
            self?.model.run(action, id: id, rows: rows)
        }
    }

    /// ⌘⌫: a destructive action only ever through a confirmation (its own, else one naming it).
    func performConfirmed(_ action: PanelAction, id: String, rows: [String]?) {
        guard action.disabled != true, !model.isBusy(id) else { return }
        let confirm = action.confirm ?? PanelConfirm(title: action.title)
        pending = PanelPendingAction(id: id, action: action, rows: rows, confirm: confirm)
    }

    func confirm(_ pending: PanelPendingAction) {
        self.pending = nil
        claimModel()
        run(pending.action, id: pending.id, rows: pending.rows)
    }
}

/// A capsule badge: fill and text from its role or tint, or the selection's foreground (spec "Badges").
struct PanelBadgeView: View {
    let text: String
    let role: PanelRole?
    let tint: String?
    var help: String?
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.backgroundProminence) private var prominence

    init(_ badge: PanelBadge) {
        text = badge.text
        role = badge.role
        tint = badge.tint
    }

    init(overflow count: Int, help: String) {
        text = "+\(count)"
        role = .neutral
        tint = nil
        self.help = help
    }

    var body: some View {
        let colors = PanelTint.colors(role: role, tint: tint)
        let tinted = PanelTint.ink(on: prominence) == .tint
        Text(text)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(tinted ? AnyShapeStyle(colors.text) : AnyShapeStyle(.primary))
            .padding(.horizontal, geometry.badgeHorizontalPadding)
            .padding(.vertical, geometry.badgeVerticalPadding)
            .background(tinted ? AnyShapeStyle(colors.fill) : AnyShapeStyle(.primary.opacity(PanelTint.selectionFillOpacity)), in: Capsule())
            .help(help ?? text)
    }
}

/// A panel's root badge on its tab (spec "Root badge"): count style, capped at "99+"; read as part of the tab's label.
public struct PanelTabBadgeView: View {
    let badge: PanelBadge

    public init(badge: PanelBadge) { self.badge = badge }

    public var body: some View {
        PanelBadgeView(PanelBadge(text: PanelTabBadge.text(badge), role: badge.role, tint: badge.tint))
            .accessibilityLabel(badge.text)
    }
}

/// A tile's or card's badges: up to `maxBadges`, the rest as one "+N" (spec "Badges").
struct PanelBadges: View {
    let badges: [PanelBadge]
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        let (shown, overflow) = geometry.visibleBadges(badges.count)
        HStack(spacing: Spacing.xs) {
            ForEach(Array(badges.prefix(shown).enumerated()), id: \.offset) { _, badge in PanelBadgeView(badge) }
            if overflow > 0 {
                PanelBadgeView(overflow: overflow, help: PanelText.overflowHelp(badges, shown: shown))
            }
        }
    }
}

/// A row's subtitle, then its badges (#1658): the subtitle shortens to `subtitleMinWidth`, then badges fold into "+N".
/// Every badge is built and measured once (#1654): a `ViewThatFits` over the folds built a line per fold tried, half a
/// row's cost as it scrolls into view.
struct PanelSubtitleLine: View {
    let subtitle: String?
    let badges: [PanelBadge]
    /// `PanelRowRoom.badgeWidth`.
    let badgeWidth: CGFloat
    @Environment(\.panelGeometry) private var geometry

    private var text: String? { subtitle?.isEmpty == false ? subtitle : nil }

    var body: some View {
        if badges.isEmpty {
            subtitleText
        } else {
            let limit = PanelListRules.badgeLimit(count: badges.count, width: badgeWidth, geometry: geometry)
            let fewest = text == nil ? 1 : 0
            PanelBadgeLine(hasSubtitle: text != nil, count: badges.count, built: limit, geometry: geometry) {
                subtitleText
                // Hidden from accessibility: the row's own label reads them, drawn or not.
                ForEach(0..<limit, id: \.self) { PanelBadgeView(badges[$0]).accessibilityHidden(true) }
                // The "+N" of every fold: which one draws is known only once the line has its width.
                ForEach(fewest..<max(fewest, min(limit + 1, badges.count)), id: \.self) { shown in
                    PanelBadgeView(overflow: badges.count - shown, help: PanelText.overflowHelp(badges, shown: shown))
                        .accessibilityHidden(true)
                }
            }
            // The badges it doesn't draw stand far past its end: clipping hides them but not their tooltips.
            .clipped()
        }
    }

    @ViewBuilder private var subtitleText: some View {
        if let text { Text(text).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
    }
}

/// `PanelSubtitleLine`'s layout: [subtitle] the `built` first badges, then a "+N" for each fold from the fewest shown.
private struct PanelBadgeLine: Layout {
    var hasSubtitle: Bool
    /// All the row's badges, also those past `built`.
    var count: Int
    var built: Int
    var geometry: PanelGeometry

    /// Past any window's edge: a pointer never reaches an undrawn badge.
    private static let undrawnOffset: CGFloat = 100_000

    /// The subviews' own sizes.
    struct Cache {
        var subtitle: CGFloat?
        var badges: [CGFloat]
        var overflow: [CGFloat]
        var height: CGFloat
    }

    private var firstBadge: Int { hasSubtitle ? 1 : 0 }
    private var fewest: Int { hasSubtitle ? 0 : 1 }

    func makeCache(subviews: Subviews) -> Cache {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let widths = sizes.map(\.width)
        return Cache(
            subtitle: hasSubtitle ? widths.first : nil,
            badges: Array(widths.dropFirst(firstBadge).prefix(built)),
            overflow: Array(widths.dropFirst(firstBadge + built)),
            height: sizes.map(\.height).max() ?? 0)
    }

    private func line(width: CGFloat, _ cache: Cache) -> (shown: Int, badges: CGFloat) {
        let overflow = { (shown: Int) in cache.overflow[shown - fewest] }
        let shown = PanelListRules.badgesShown(
            of: count, badges: cache.badges, overflow: overflow, subtitle: cache.subtitle, width: width, geometry: geometry)
        return (shown, PanelListRules.badgesWidth(cache.badges, shown: shown, of: count, overflow: overflow))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? .infinity
        let own = (cache.subtitle.map { $0 + Spacing.s } ?? 0) + line(width: width, cache).badges
        return CGSize(width: min(own, width), height: cache.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let (shown, badges) = line(width: bounds.width, cache)
        var x = bounds.minX
        func place(_ index: Int, width: CGFloat) {
            subviews[index].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: width, height: nil))
            x += width
        }
        if let subtitle = cache.subtitle {
            place(0, width: max(0, min(subtitle, bounds.width - Spacing.s - badges)))
            x += Spacing.s
        }
        for index in 0..<shown {
            // Alone on the line, the last badge left truncates rather than run past the edge.
            let room = !hasSubtitle && shown == 1 ? max(0, bounds.width - (badges - cache.badges[0])) : .infinity
            let whole = cache.badges[index] <= room
            // Truncated text is narrower than the room it was given: "+N" follows it.
            place(firstBadge + index, width: whole
                ? cache.badges[index] : subviews[firstBadge + index].sizeThatFits(ProposedViewSize(width: room, height: nil)).width)
            x += Spacing.xs
        }
        let drawnOverflow = shown < count ? shown - fewest : nil
        if let drawnOverflow { place(firstBadge + built + drawnOverflow, width: cache.overflow[drawnOverflow]) }
        for index in subviews.indices where index >= firstBadge + shown && index != drawnOverflow.map({ firstBadge + built + $0 }) {
            subviews[index].place(at: CGPoint(x: bounds.maxX + Self.undrawnOffset, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        }
    }
}

/// A row or card icon in its slot: accent of its role or tint (the selection's foreground on an emphasized one),
/// secondary without either.
struct PanelIconView: View {
    let icon: PanelIcon
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Image(systemName: icon.symbol)
            .foregroundStyle(style)
            .frame(width: geometry.iconSlot, height: geometry.iconSlot)
            .accessibilityHidden(true)
    }

    private var style: AnyShapeStyle {
        if PanelTint.ink(on: prominence) == .selection { return AnyShapeStyle(.primary) }
        guard icon.role != nil || icon.tint != nil else { return AnyShapeStyle(.secondary) }
        return AnyShapeStyle(PanelTint.colors(role: icon.role, tint: icon.tint).accent)
    }
}

extension EnvironmentValues {
    /// The time a panel's dates are relative to, renewed every minute (`PanelClock`); nil = now.
    @Entry var panelNow: Date?
}

/// What tests count (#1676): the row, tile and card bodies run, and the texts and icons their
/// drawings resolved, and the drawings of rows made.
@MainActor final class PanelProbe {
    var bodies = 0
    var resolved = 0
    var drawn = 0
}

extension EnvironmentValues {
    /// Set by tests only.
    @Entry var panelProbe: PanelProbe?
}

/// Renews `\.panelNow` every minute: one clock per panel (#1673), not a `TimelineView` per date.
struct PanelClock: ViewModifier {
    var interval: TimeInterval = 60
    @State private var now = Date.now
    /// Fixed: a schedule from the current time would start over at each renewal, and renew again at once.
    @State private var start = Date.now

    func body(content: Content) -> some View {
        content
            .environment(\.panelNow, now)
            .background {
                TimelineView(.periodic(from: start, by: interval)) { context in
                    Color.clear.onChange(of: context.date) { _, date in now = date }
                }
                .accessibilityHidden(true)
            }
    }
}

/// A trailing accessory (spec "Accessories"): whole, but a text one stops at `accessoryTextMaxWidth`.
struct PanelAccessoryView: View {
    let accessory: PanelAccessory
    /// A table's cell: its column bounds a text, and one with an action reads as a link.
    var inCell = false
    var isLink = false
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.panelNow) private var now
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        sized
            .font(.callout)
            .foregroundStyle(!isLink ? AnyShapeStyle(.secondary) : PanelTint.ink(on: prominence) == .tint ? AnyShapeStyle(.link) : AnyShapeStyle(.primary))
            .lineLimit(1)
    }

    @ViewBuilder private var sized: some View {
        if case .text = accessory {
            content
        } else {
            content.fixedSize()
        }
    }

    @ViewBuilder private var content: some View {
        switch accessory {
        case .text(let text):
            PanelCappedWidth(maxWidth: inCell ? .infinity : geometry.accessoryTextMaxWidth) { Text(text).help(text) }
        case .date(let iso):
            Text(PanelText.shortRelative(iso, now: now ?? .now) ?? iso)
                .help(PanelText.absolute(iso))
        case .count(let count, let symbol):
            HStack(spacing: Spacing.xxs) {
                if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
                Text("\(count)").monospacedDigit()
            }
        case .symbol(let symbol, let label):
            Image(systemName: symbol).help(label).accessibilityLabel(label)
        case .progress(let value?):
            ProgressView(value: value).progressViewStyle(.circular).controlSize(.mini)
                .help(PanelText.accessory(accessory, now: .now) ?? "")
        case .progress(nil):
            ProgressView().controlSize(.mini)
        case .unknown:
            PanelUnknownMark()
        }
    }
}

/// Its child at its own width, up to `maxWidth` (a `maxWidth` frame would take the room it doesn't need).
struct PanelCappedWidth: Layout {
    var maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let width = min(child.sizeThatFits(.unspecified).width, maxWidth, proposal.width ?? .infinity)
        return CGSize(width: width, height: child.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// "Needs a newer Percolator" in a node's place (spec "Unknown node or field").
struct PanelUnknownPlaceholder: View {
    var body: some View {
        Label(String(localized: "Needs a newer Percolator", bundle: #bundle), systemImage: "questionmark.square.dashed")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.m)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(PanelIDs.unknown)
    }
}

/// The unknown placeholder at accessory size.
struct PanelUnknownMark: View {
    var body: some View {
        Image(systemName: "questionmark.square.dashed")
            .foregroundStyle(.secondary)
            .help(String(localized: "Needs a newer Percolator", bundle: #bundle))
            .accessibilityLabel(String(localized: "Needs a newer Percolator", bundle: #bundle))
    }
}

/// A button for a panel action: symbol + title (or icon only), primary prominent, destructive role; busy shows a small
/// progress view in the symbol's place and ignores clicks (spec "Busy"); a failed click (any client's, #1424) shows a
/// warning there with the reason as help, until the next tree or click.
struct PanelActionButton: View {
    let action: PanelAction
    let id: String
    /// What its busy and failed marks go by, when `id` isn't enough (`PanelIDs.actKey`).
    var key: String?
    let rows: [String]?
    var title: String?
    var iconOnly = false
    /// In a detail's glass bar (#1587): only a primary one has a fill of its own.
    var inBar = false
    let runner: PanelActionRunner

    // Outside everything, so the bar's hover knows it too.
    var body: some View { button.disabled(action.disabled == true) }

    @ViewBuilder private var button: some View {
        let key = key ?? id
        let busy = runner.model.isBusy(key)
        let failure = busy ? nil : runner.model.actFailure(key)
        let label = title ?? action.title
        let button = Button(role: action.style == .destructive ? .destructive : nil) {
            runner.perform(action, id: key, rows: rows)
        } label: {
            HStack(spacing: Spacing.xs) {
                if busy {
                    ProgressView().controlSize(.small)
                } else if failure != nil {
                    PanelActFailureMark()
                } else if let symbol = action.symbol {
                    Image(systemName: symbol)
                }
                if !iconOnly || action.symbol == nil { Text(label).lineLimit(1) }
            }
            .modifier(PanelBarLabel(inBar: inBar, iconOnly: iconOnly, filled: action.style == .primary))
        }
        .allowsHitTesting(!busy)
        .help(failure.map { PanelText.actFailed(label, $0) } ?? label)
        .accessibilityLabel(label)
        .accessibilityValue(failure.map { PanelText.actFailed(label, $0) } ?? "")
        .accessibilityIdentifier(id)
        if action.style == .primary {
            let filled = button.buttonStyle(.borderedProminent).buttonBorderShape(inBar ? .capsule : .automatic)
            if inBar { filled.modifier(PanelBarHover(filled: true)) } else { filled }
        } else if inBar {
            button.buttonStyle(.plain).modifier(PanelBarHover())
        } else {
            button
        }
    }
}

/// A bar button's label: bar symbols, and the room of a bar control unless the button's own fill pads it.
private struct PanelBarLabel: ViewModifier {
    let inBar: Bool
    let iconOnly: Bool
    let filled: Bool

    func body(content: Content) -> some View {
        if inBar {
            let label = content.font(iconOnly ? BarSymbol.font : .body.weight(.medium))
            if filled {
                label
            } else {
                label.padding(.horizontal, iconOnly ? 0 : Spacing.m).modifier(PanelBarControl())
            }
        } else {
            content
        }
    }
}

/// The empty, loading and error nodes, as a body or a detail (spec "Empty, loading, error").
struct PanelStateView: View {
    let node: PanelNode
    /// The row or card whose detail this is; nil = the body.
    var owner: String?
    let runner: PanelActionRunner

    var body: some View {
        switch node {
        case .empty(let empty):
            ContentUnavailableView {
                Label(empty.title, systemImage: empty.symbol ?? "tray")
            } description: {
                if let message = empty.message { Text(message) }
            } actions: {
                if let action = empty.action {
                    let id = PanelIDs.action("empty", 0)
                    PanelActionButton(action: action, id: id, key: PanelIDs.actKey(id, owner: owner), rows: nil, runner: runner)
                }
            }
            .emptyStateFill()
            .frame(maxWidth: ContentWidth.statePanel)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(PanelIDs.empty)
        case .loading(let loading):
            VStack(spacing: Spacing.m) {
                DelayedProgressView()
                if let title = loading.title { Text(title).foregroundStyle(.secondary) }
            }
            .emptyStateFill()
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(PanelIDs.loading)
        case .error(let error):
            PanelErrorContent(title: error.title, message: error.message, retry: error.retry == true && runner.model.canRefresh ? { runner.model.refresh() } : nil)
        default:
            PanelUnknownPlaceholder()
        }
    }
}

/// An error state: triangle, title, selectable message, optional Retry.
struct PanelErrorContent: View {
    let title: String
    let message: String?
    let retry: (() -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(title)
            } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.statusError)
            }
        } description: {
            if let message { Text(message).textSelection(.enabled) }
        } actions: {
            if let retry {
                Button(String(localized: "Retry", bundle: #bundle), action: retry)
                    .accessibilityIdentifier(PanelIDs.retry)
            }
        }
        .emptyStateFill()
        .frame(maxWidth: ContentWidth.statePanel)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(PanelIDs.error)
    }
}

/// The mark of a failed click (#1424): a warning in the error role's colour; its words are the control's help and value.
struct PanelActFailureMark: View {
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(PanelTint.ink(on: prominence) == .selection
                ? AnyShapeStyle(.primary) : AnyShapeStyle(PanelTint.colors(role: .error, tint: nil).text))
            .accessibilityHidden(true)
    }
}
