import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Above the composer while the agent's account is at a usage limit: which limit, when it resets, and what the person
/// can do. A wait, not a failure, so its glyph uses the waiting tone. A card lined up with the composer bubble (#1079,
/// #1442: the plain card frame, inset, standard buttons), never a full-width band. It re-reads the clock every 30 s, so a limit that
/// passes its reset disappears without waiting for the daemon to clear it. While it shows, the turn it speaks for has
/// no footer (`TranscriptBuilder.limitTurn`).
struct LimitBanner: View {
    let limit: AgentLimit
    let accountName: String?
    /// The agents continue on their own after the reset (#1399).
    var autoResumes = false
    /// The accounts the session can switch to; empty when it can't (locked, or no other account).
    let accountChoices: [AccountPickerEntry]
    let onSwitchAccount: ((AccountID?) -> Void)?
    let onOpenURL: (URL) -> Void
    /// Where Get more usage goes; nil (a provider with no usage page) hides the button.
    var usageURL: URL? = LimitBannerModel.claudeUsageURL
    @Environment(\.transcriptStyle) private var style

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let model = LimitBannerModel(
                limit: limit, accountName: accountName,
                canSwitchAccount: LimitBannerModel.canSwitchAccount(hasHandler: onSwitchAccount != nil, choices: accountChoices),
                now: context.date, autoResumes: autoResumes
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
                    .buttonStyle(.bordered)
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
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .fixedSize()
                .accessibilityIdentifier("limit-switch-account")
            }
        }
        .controlSize(.small)
        // The plain card frame (#1442): the clock glyph carries the waiting colour.
        .padding(style.card.padding)
        // Opaque under the card's shape only, so rows don't read through it but do around the card (#1397).
        .background(Color.platformWindowBackground, in: .rect(cornerRadius: style.card.cornerRadius))
        .overlay(RoundedRectangle(cornerRadius: style.card.cornerRadius)
            .strokeBorder(Color.primary.opacity(style.card.hairlineOpacity)))
        // The card's edges line up with the composer bubble's below it.
        .padding(.horizontal, ComposerMetrics.capsulePadding)
        .padding(.top, Spacing.s)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("limit-banner")
    }

    /// The reset time and the account, on one line.
    private static func detail(_ model: LimitBannerModel) -> String? {
        let parts = [model.resetText, model.accountName].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
