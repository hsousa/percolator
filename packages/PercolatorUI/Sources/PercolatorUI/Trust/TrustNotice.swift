import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The read-only trust line a client without a trust review (iOS, #1271) shows above a session's agent: what its
/// checkout commits that waits for approval and what that costs (`TrustReviewText.banner`). Asks the daemon for the
/// session's own scope when shown; draws nothing until it has answered or while nothing waits. A full-width bar for a
/// safe-area inset.
public struct TrustNotice: View {
    let scope: TrustScope
    let trust: TrustCenter

    public init(scope: TrustScope, trust: TrustCenter) {
        self.scope = scope
        self.trust = trust
    }

    public var body: some View {
        content.task(id: scope) { await trust.refresh(scope) }
    }

    @ViewBuilder private var content: some View {
        if trust.needsReview(scope), let status = trust.status(for: scope) {
            Label {
                Text(TrustReviewText.banner(status)).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "lock.shield")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("trust-notice")
        } else {
            Color.clear.frame(height: 0)
        }
    }
}
