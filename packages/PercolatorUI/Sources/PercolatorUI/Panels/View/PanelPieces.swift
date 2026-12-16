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

/// Runs a panel's actions for its views: straight away, or after the native confirmation the action asks for (spec
/// "Actions"). Every call is a person's click.
@MainActor @Observable
final class PanelActionRunner {
    let model: PanelTabModel
    var pending: PanelPendingAction?

    init(model: PanelTabModel) { self.model = model }

    func perform(_ action: PanelAction, id: String, rows: [String]?) {
        guard action.disabled != true, !model.isBusy(id) else { return }
        if let confirm = action.confirm {
            pending = PanelPendingAction(id: id, action: action, rows: rows, confirm: confirm)
        } else {
            model.run(action, id: id, rows: rows)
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
        model.run(pending.action, id: pending.id, rows: pending.rows)
    }
}

/// A capsule badge: fill and text from its role or tint (spec "Badges").
struct PanelBadgeView: View {
    let text: String
    let role: PanelRole?
    let tint: String?
    var help: String?
    @Environment(\.panelGeometry) private var geometry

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
        Text(text)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(colors.text)
            .padding(.horizontal, geometry.badgeHorizontalPadding)
            .padding(.vertical, geometry.badgeVerticalPadding)
            .background(colors.fill, in: Capsule())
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

/// A row's badges: up to `maxBadges`, the rest as one "+N" (spec "Badges").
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

/// A row or card icon in its slot: accent of its role or tint, secondary without either.
struct PanelIconView: View {
    let icon: PanelIcon
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        let tinted = icon.role != nil || icon.tint != nil
        Image(systemName: icon.symbol)
            .foregroundStyle(tinted ? AnyShapeStyle(PanelTint.colors(role: icon.role, tint: icon.tint).accent) : AnyShapeStyle(.secondary))
            .frame(width: geometry.iconSlot, height: geometry.iconSlot)
            .accessibilityHidden(true)
    }
}

/// A trailing accessory (spec "Accessories").
struct PanelAccessoryView: View {
    let accessory: PanelAccessory

    var body: some View {
        content
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    @ViewBuilder private var content: some View {
        switch accessory {
        case .text(let text):
            Text(text).help(text)
        case .date(let iso):
            TimelineView(.periodic(from: .now, by: 60)) { context in
                Text(PanelText.shortRelative(iso, now: context.date) ?? iso)
            }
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

/// A node this renderer doesn't draw yet (form #1420, grid and board #1421): a neutral placeholder naming it.
struct PanelNotYetDrawn: View {
    let kind: String

    var body: some View {
        ContentUnavailableView(
            String(localized: "Not drawn here yet", bundle: #bundle), systemImage: "hammer",
            description: Text(String(localized: "This Percolator can't draw a panel \(kind) yet.", bundle: #bundle)))
            .emptyStateFill()
            .accessibilityIdentifier(PanelIDs.unknown)
    }
}

/// A button for a panel action: symbol + title (or icon only), primary prominent, destructive role; busy shows a small
/// progress view in the symbol's place and ignores clicks (spec "Busy").
struct PanelActionButton: View {
    let action: PanelAction
    let id: String
    let rows: [String]?
    var title: String?
    var iconOnly = false
    let runner: PanelActionRunner

    var body: some View {
        let busy = runner.model.isBusy(id)
        let label = title ?? action.title
        let button = Button(role: action.style == .destructive ? .destructive : nil) {
            runner.perform(action, id: id, rows: rows)
        } label: {
            HStack(spacing: Spacing.xs) {
                if busy {
                    ProgressView().controlSize(.small)
                } else if let symbol = action.symbol {
                    Image(systemName: symbol)
                }
                if !iconOnly || action.symbol == nil { Text(label).lineLimit(1) }
            }
        }
        .disabled(action.disabled == true)
        .allowsHitTesting(!busy)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
        if action.style == .primary {
            button.buttonStyle(.borderedProminent)
        } else {
            button
        }
    }
}

/// The empty, loading and error nodes, as a body or a detail (spec "Empty, loading, error").
struct PanelStateView: View {
    let node: PanelNode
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
                    PanelActionButton(action: action, id: PanelIDs.action("empty", 0), rows: nil, runner: runner)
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
