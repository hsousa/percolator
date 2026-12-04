import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Shown above a session whose checkout commits commands or Claude files nobody has approved. Judged on the session's
/// own workspace (#1271): its Claude files are what its agents launch with, whatever the project root holds. Never
/// blocks the session; stays hidden until the daemon has answered for it.
struct TrustBanner: View {
    let projectID: ProjectID
    let sessionID: SessionID
    let scene: SceneModel
    let host: HostScope

    private var scope: TrustScope { TrustScope(projectID: projectID, sessionID: sessionID) }

    var body: some View {
        content.task(id: scope) { await host.trust.refresh(scope) }
    }

    @ViewBuilder private var content: some View {
        if host.trust.needsReview(scope), let status = host.trust.status(for: scope) {
            HStack(spacing: Spacing.m) {
                Image(systemName: "lock.shield").foregroundStyle(.statusWaiting)
                Text(TrustReviewText.banner(status))
                Spacer()
                Button("Review…") { scene.trustReview = SceneModel.TrustReview(status: status, sessionID: sessionID) }
                    .accessibilityIdentifier("trust-review-button")
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            .background(.bar)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("trust-banner")
        } else if host.trust.status(for: scope) != nil {
            // Nothing to review and the daemon has answered: UI tests wait for this before asserting no banner.
            Color.clear.frame(height: 1)
                .accessibilityElement()
                .accessibilityIdentifier("trust-status-loaded")
        } else {
            Color.clear.frame(height: 0)
        }
    }
}
