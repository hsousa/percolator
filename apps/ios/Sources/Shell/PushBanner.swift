import PercolatorUI
import SwiftUI

/// Above the sessions list while push is on but broken (#1128; rule: PercolatorUI `PushBannerPresentation`). Tap opens
/// Settings ▸ Notifications. Id `sessions.pushBanner`.
struct PushBanner: View {
    let banner: PushBannerPresentation
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: Spacing.s) {
                Image(systemName: "bell.slash.fill")
                    .foregroundStyle(Color.statusWaiting)
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(banner.title).font(.subheadline.weight(.semibold))
                    Text(banner.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
            .padding(Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassEffect(in: .rect(cornerRadius: 16))
        .padding(.horizontal, Spacing.m)
        .padding(.bottom, Spacing.s)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sessions.pushBanner")
        .accessibilityHint("Opens notification settings")
    }
}
