import PercolatorClient
import SwiftUI

/// What an `AccountUsageRow` says to accessibility and draws in its bar and percent. Pure.
enum AccountUsageRowText {
    /// "Claude, work, 5-hour limit, 62%, Resets in 2 hr"; without a 5-hour window "Claude, work, no usage data yet".
    static func label(_ row: FooterAccountRow) -> String {
        var parts = [row.providerName]
        if let account = row.accountLabel { parts.append(account) }
        if let window = row.fiveHour {
            parts.append(window.accessibilityLabel)
        } else {
            parts.append(String(localized: "no usage data yet", bundle: #bundle))
        }
        return parts.joined(separator: ", ")
    }

    /// The 5-hour window's spoken value; empty without one.
    static func value(_ row: FooterAccountRow) -> String { row.fiveHour?.spoken ?? "" }

    /// "62%", or a dash without a window (a window past its reset already carries the dash).
    static func percent(_ row: FooterAccountRow) -> String { row.fiveHour?.percentText ?? StatusBarModel.dash }

    /// Nothing to show: no window or past its reset (tertiary bar, no tick, dash).
    static func isStale(_ row: FooterAccountRow) -> Bool { row.fiveHour?.isPastReset ?? true }
}

enum FooterLayoutPart: Hashable, Sendable { case mark, label, bar, percent }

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

/// One account line of the footer: mark | "Provider · account" | 5-hour bar | percent, on the fixed grid of
/// `SidebarFooterMetrics`. One `.ignore` leaf `footer-account-<id>`; a click opens the account's usage popover.
struct AccountUsageRow: View {
    let row: FooterAccountRow
    @State private var showsPopover = false

    var body: some View {
        Button { showsPopover = true } label: { line }
            .buttonStyle(.plain)
            .popover(isPresented: $showsPopover, arrowEdge: .trailing) { AccountUsagePopover(row: row) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: AccountUsageRowText.label(row)))
            .accessibilityValue(Text(verbatim: AccountUsageRowText.value(row)))
            .accessibilityIdentifier("footer-account-\(row.id)")
    }

    private var line: some View {
        let window = row.fiveHour
        let stale = AccountUsageRowText.isStale(row)
        return HStack(spacing: SidebarFooterMetrics.columnSpacing) {
            ProviderMark(icon: row.icon)
                .frame(width: SidebarFooterMetrics.markWidth)
                .footerAnchor(row.id, .mark)
            label
                .frame(maxWidth: .infinity, alignment: .leading)
                .footerAnchor(row.id, .label)
            UsageMeter(
                fraction: stale ? 0 : window?.barFraction ?? 0, elapsed: stale ? nil : window?.elapsed,
                fill: stale ? AnyShapeStyle(.tertiary) : window?.level.fillStyle ?? AnyShapeStyle(.tertiary),
                barHeight: SidebarFooterMetrics.barHeight
            )
            .frame(width: SidebarFooterMetrics.barWidth)
            .footerAnchor(row.id, .bar)
            Text(verbatim: AccountUsageRowText.percent(row))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(stale ? AnyShapeStyle(.tertiary) : window?.level.percentStyle ?? AnyShapeStyle(.tertiary))
                .lineLimit(1)
                .frame(width: SidebarFooterMetrics.percentWidth, alignment: .trailing)
                .footerAnchor(row.id, .percent)
        }
        .contentShape(Rectangle())
    }

    private var label: some View {
        let name = Text(verbatim: row.providerName).fontWeight(.medium)
        return Group {
            if let account = row.accountLabel {
                Text("\(name)\(Text(verbatim: " · \(account)").foregroundStyle(.secondary))")
            } else {
                name
            }
        }
        .font(.caption)
        .lineLimit(1)
        .truncationMode(.tail)
    }
}
