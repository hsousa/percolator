import PercolatorClient
import SwiftUI

/// What an `AccountUsageRow` says to accessibility, in its tooltip, and draws in its two meters (#364). Pure.
enum AccountUsageRowText {
    /// "Claude, work, 5-hour limit, 62%, Resets in 2 hr, Weekly limit, 18%, Resets Sat 5:00 AM"; a missing window is
    /// "Weekly limit, no data"; without either "Claude, work, no usage data yet". Keeps the provider name: the mark that
    /// replaces it on screen is visual only.
    static func label(_ row: FooterAccountRow) -> String {
        var parts = [row.providerName]
        if let account = row.accountLabel { parts.append(account) }
        if row.fiveHour == nil, row.sevenDay == nil {
            parts.append(String(localized: "no usage data yet", bundle: #bundle))
        } else {
            parts.append(spokenWindow(row.fiveHour, title: StatusBarModel.fiveHourTitle))
            parts.append(spokenWindow(row.sevenDay, title: StatusBarModel.sevenDayTitle))
        }
        return parts.joined(separator: ", ")
    }

    private static func spokenWindow(_ window: StatusBarModel.WindowRow?, title: String) -> String {
        window?.accessibilityLabel ?? "\(title), \(noData)"
    }

    private static var noData: String { String(localized: "no data", bundle: #bundle) }

    /// The windows' spoken values, 5-hour then weekly, "; "-separated; empty without either.
    static func value(_ row: FooterAccountRow) -> String {
        [row.fiveHour, row.sevenDay].compactMap { $0?.spoken }.filter { !$0.isEmpty }.joined(separator: "; ")
    }

    /// Nothing to show: no window or past its reset (empty tertiary bar, no tick).
    static func isStale(_ window: StatusBarModel.WindowRow?) -> Bool { window?.isPastReset ?? true }

    /// The bar fill's colour level: the window's own, raised to warning when on pace to run out (#826); nil when stale.
    static func fillLevel(_ window: StatusBarModel.WindowRow?) -> StatusBarModel.Level? {
        guard let window, !window.isPastReset else { return nil }
        return window.atRisk && window.level == .normal ? .warning : window.level
    }

    /// "Claude · work", then one line per window: "5-hour: 62% · Resets in 2 hr", "Weekly: no data"; past its reset
    /// only the reset ("5-hour: Reset at 4:10 PM").
    static func help(_ row: FooterAccountRow) -> String {
        let header = [row.providerName, row.accountLabel].compactMap(\.self).joined(separator: " · ")
        func line(_ window: StatusBarModel.WindowRow?, _ name: String) -> String {
            guard let window else { return "\(name): \(noData)" }
            let figures = window.isPastReset ? [window.resetText] : [window.percentText, window.resetText]
            return "\(name): \(figures.filter { !$0.isEmpty }.joined(separator: " · "))"
        }
        return [
            header,
            line(row.fiveHour, String(localized: "5-hour", bundle: #bundle)),
            line(row.sevenDay, String(localized: "Weekly", bundle: #bundle)),
        ].joined(separator: "\n")
    }
}

enum FooterLayoutPart: Hashable, Sendable { case mark, label, bar, percent, weekBar }

struct FooterLayoutSlot: Hashable, Sendable {
    let row: String
    let part: FooterLayoutPart
}

struct FooterLayoutAnchors: PreferenceKey {
    static let defaultValue: [FooterLayoutSlot: Anchor<CGRect>] = [:]
    static func reduce(value: inout [FooterLayoutSlot: Anchor<CGRect>], nextValue: () -> [FooterLayoutSlot: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    func footerAnchor(_ row: String, _ part: FooterLayoutPart) -> some View {
        anchorPreference(key: FooterLayoutAnchors.self, value: .bounds) { [FooterLayoutSlot(row: row, part: part): $0] }
    }
}

/// One account line of the footer: mark | label | 5-hour bar | weekly bar, on the fixed grid of `SidebarFooterMetrics`
/// (#364: bars only; the figures are in the tooltip, popover and accessibility label). One `.ignore` leaf
/// `footer-account-<id>`; hover names both windows with their percents and resets, a click opens the usage popover.
struct AccountUsageRow: View {
    let row: FooterAccountRow
    @State private var showsPopover = false

    var body: some View {
        Button { showsPopover = true } label: { line }
            .buttonStyle(.plain)
            .help(Text(verbatim: AccountUsageRowText.help(row)))
            .popover(isPresented: $showsPopover, arrowEdge: .trailing) { AccountUsagePopover(row: row) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: AccountUsageRowText.label(row)))
            .accessibilityValue(Text(verbatim: AccountUsageRowText.value(row)))
            .accessibilityIdentifier("footer-account-\(row.id)")
    }

    private var line: some View {
        HStack(spacing: SidebarFooterMetrics.columnSpacing) {
            ProviderMark(icon: row.icon)
                .frame(width: SidebarFooterMetrics.markWidth)
                .footerAnchor(row.id, .mark)
            Text(verbatim: row.displayLabel)
                .font(.caption)
                .fontWeight(.medium)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .footerAnchor(row.id, .label)
            meter(row.fiveHour, part: .bar)
            meter(row.sevenDay, part: .weekBar)
        }
        .contentShape(Rectangle())
    }

    private func meter(_ window: StatusBarModel.WindowRow?, part: FooterLayoutPart) -> some View {
        let level = AccountUsageRowText.fillLevel(window)
        return UsageMeter(
            fraction: level == nil ? 0 : window?.barFraction ?? 0, elapsed: level == nil ? nil : window?.elapsed,
            fill: level?.fillStyle ?? AnyShapeStyle(.tertiary),
            barHeight: SidebarFooterMetrics.barHeight
        )
        .frame(width: SidebarFooterMetrics.barWidth)
        .footerAnchor(row.id, part)
    }
}
