import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Shown above a session whose project's repo commits commands nobody has approved. Never blocks the session.
/// Stays hidden until the daemon has answered for the project.
struct TrustBanner: View {
    @Environment(AppModel.self) private var app
    let projectID: ProjectID
    let scene: SceneModel

    var body: some View {
        if app.trust.needsReview(projectID), let status = app.trust.status(for: projectID) {
            HStack(spacing: Spacing.m) {
                Image(systemName: "lock.shield").foregroundStyle(.orange)
                Text(message(status))
                Spacer()
                Button("Review…") { scene.trustReview = SceneModel.TrustReview(status: status) }
                    .accessibilityIdentifier("trust-review-button")
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            .background(.bar)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("trust-banner")
        } else if app.trust.status(for: projectID) != nil {
            // Nothing to review and the daemon has answered: UI tests wait for this before asserting no banner.
            Color.clear.frame(height: 1)
                .accessibilityElement()
                .accessibilityIdentifier("trust-status-loaded")
        }
    }

    private func message(_ status: ProjectTrustStatus) -> String {
        let count = status.items.count
        return status.state == .changed
            ? "This repo's commands changed since you approved them. They are ignored until you review them again."
            : "This repo wants to run \(count) command\(count == 1 ? "" : "s"). "
                + "They are ignored until you approve them."
    }
}
