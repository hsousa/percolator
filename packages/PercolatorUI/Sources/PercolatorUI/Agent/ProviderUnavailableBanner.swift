import PercolatorClient
import SwiftUI

/// Above an agent whose provider isn't registered on the host or can't run there (#235): the composer below is disabled,
/// the transcript stays readable. New Session… starts over in the same project; Archive… asks first. A nil action hides
/// its button.
struct ProviderUnavailableBanner: View {
    let block: ProviderBlock
    let onNewSession: (() -> Void)?
    let onArchive: (() -> Void)?

    /// The banner's headline: the provider and the host's reason.
    static func message(for block: ProviderBlock) -> String {
        String(localized: "\(block.name) isn't available: \(block.reason)", bundle: .module)
    }

    var body: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusError).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(verbatim: Self.message(for: block))
                    .font(.callout.weight(.semibold))
                    .accessibilityIdentifier("provider-unavailable-reason")
                Text("This conversation can't continue here. Its transcript stays readable.", bundle: .module)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let onNewSession {
                Button(action: onNewSession) { Text("New Session…", bundle: .module) }
                    .accessibilityIdentifier("provider-unavailable-new-session")
            }
            if let onArchive {
                Button(action: onArchive) { Text("Archive…", bundle: .module) }
                    .accessibilityIdentifier("provider-unavailable-archive")
            }
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("provider-unavailable-banner")
    }
}
