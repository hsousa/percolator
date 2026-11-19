import PercolatorProtocol
import SwiftUI

/// The sidebar footer's popover for one account: `UsagePopover`'s limits section without the session's context item.
/// "Plan usage limits · <plan>" with the account at its right, the 5-hour and weekly items, then one weekly item per model (each a dash and a tertiary bar
/// past a reset), then when the figures were recorded.
struct AccountUsagePopover: View {
    let row: FooterAccountRow
    @Environment(\.usageRefresh) private var refreshUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.m) {
                Text(verbatim: StatusBarModel.limitsHeader(plan: row.plan, stripClaude: row.provider == .claude))
                Spacer(minLength: Spacing.m)
                Text(verbatim: row.accountName).lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .padding(.bottom, Spacing.l)
            if let headline = row.pace.headline {
                UsagePaceHeadline(headline: headline, id: "account-usage-pace").padding(.bottom, Spacing.l)
            }
            if row.hasWindows {
                VStack(alignment: .leading, spacing: UsagePopover.itemSpacing) {
                    if let window = row.fiveHour { item(window, id: "account-usage-5h") }
                    if let window = row.sevenDay { item(window, id: "account-usage-7d") }
                    ForEach(Array(row.modelWeekly.enumerated()), id: \.offset) { index, window in
                        item(window, id: "account-usage-model-\(index)")
                    }
                }
            } else {
                Text("Usage appears after the first reply", bundle: .module).foregroundStyle(.secondary)
            }
            if row.hasWindows, let footer = row.updatedText {
                Text(verbatim: footer).font(.caption).foregroundStyle(.secondary).padding(.top, Spacing.l)
            }
        }
        .font(.body)
        .padding(.vertical, UsagePopover.verticalPadding)
        .padding(.horizontal, UsagePopover.horizontalPadding)
        .frame(width: UsagePopover.width)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("account-usage-popover")
        .onAppear { refreshUsage(row.id) }
    }

    private func item(_ window: StatusBarModel.WindowRow, id: String) -> some View {
        UsageItem(window: window)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: window.accessibilityLabel))
            .accessibilityValue(Text(verbatim: window.spoken))
            .accessibilityIdentifier(id)
    }
}
