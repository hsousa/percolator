import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Above the composer while the agent's account is at a usage limit: which limit, when it resets, and what the person
/// can do. A wait, not a failure, so it uses the waiting tone. It re-reads the clock every 30 s, so a limit that passes
/// its reset disappears without waiting for the daemon to clear it.
struct LimitBanner: View {
    /// The content's horizontal inset: the background spans the surface, the content lines up with the blocks above.
    nonisolated static let horizontalPadding = AgentSurfaceRules.blockInset

    let limit: AgentLimit
    let accountName: String?
    /// The accounts the session can switch to; empty when it can't (locked, or no other account).
    let accountChoices: [AccountPickerEntry]
    let onSwitchAccount: ((AccountID?) -> Void)?
    let onOpenURL: (URL) -> Void
    /// Where Get more usage goes; nil (a provider with no usage page) hides the button.
    var usageURL: URL? = LimitBannerModel.claudeUsageURL

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let model = LimitBannerModel(
                limit: limit, accountName: accountName,
                canSwitchAccount: LimitBannerModel.canSwitchAccount(hasHandler: onSwitchAccount != nil, choices: accountChoices),
                now: context.date
            )
            if model.isActive { content(model) }
        }
    }

    private func content(_ model: LimitBannerModel) -> some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: "clock.fill").foregroundStyle(.statusWaiting).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(verbatim: model.title).font(.callout.weight(.semibold))
                if let detail = Self.detail(model) {
                    Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer()
            if let usageURL {
                Button { onOpenURL(usageURL) } label: { Text("Get more usage", bundle: .module) }
                    .accessibilityIdentifier("limit-usage")
            }
            if model.showsSwitchAccount, let onSwitchAccount {
                Menu {
                    ForEach(accountChoices) { entry in
                        Button {
                            onSwitchAccount(entry.accountID)
                        } label: {
                            Text(verbatim: entry.subtitle.map { "\(entry.title) (\($0))" } ?? entry.title)
                        }
                        .accessibilityIdentifier("limit-switch-account-\(entry.id)")
                    }
                } label: {
                    Text("Switch account", bundle: .module)
                }
                .fixedSize()
                .accessibilityIdentifier("limit-switch-account")
            }
        }
        .padding(.horizontal, Self.horizontalPadding)
        .padding(.vertical, Spacing.m)
        .background(.statusWaiting.opacity(0.12))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("limit-banner")
    }

    /// The reset time and the account, on one line.
    private static func detail(_ model: LimitBannerModel) -> String? {
        let parts = [model.resetText, model.accountName].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
