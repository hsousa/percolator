import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Lists what a repo asks Percolator to run. It holds the status the person was shown, so an approval names exactly
/// that fingerprint; the daemon refuses it if the repo has changed since.
struct TrustReviewSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let status: ProjectTrustStatus
    let changedWhileReviewing: Bool
    let scene: SceneModel
    @State private var isApproving = false
    @State private var failure: String?
    @State private var expanded: Set<String> = []

    private static let valueLimit = 200

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text("Run this repo's commands?").font(.headline)
            if status.state == .changed {
                Text("These commands changed since you approved them. "
                    + "Percolator ignores them until you review them again.")
                    .accessibilityIdentifier("trust-changed-note")
            } else {
                Text("This repo asks Percolator to run the following. Percolator ignores them until you approve.")
            }
            if changedWhileReviewing {
                Text("The commands changed while you were reviewing them. Review them again.")
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("trust-stale-note")
            }
            List(rows) { row in
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    // Repo-controlled strings: verbatim, with control and bidi characters made visible.
                    Text(verbatim: TrustDisplay.visible(row.item.key)).font(.callout.monospaced())
                    valueText(row)
                    Text(verbatim: TrustDisplay.visible(row.item.file)).font(.caption).foregroundStyle(.tertiary)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("trust-item-\(row.item.key)")
            }
            .frame(minHeight: 120)
            if let hash = status.hash {
                Text(verbatim: "Fingerprint \(hash.prefix(12))").font(.caption.monospaced()).foregroundStyle(.tertiary)
            }
            if let failure {
                Text(verbatim: failure).foregroundStyle(.red).accessibilityIdentifier("trust-error")
            }
            HStack {
                Spacer()
                Button("Not Now") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Trust These Commands") { approve() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isApproving || status.hash == nil)
                    .accessibilityIdentifier("trust-approve")
            }
        }
        .padding(Spacing.xl)
        .frame(width: 520)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trust-review")
    }

    @ViewBuilder
    private func valueText(_ row: Row) -> some View {
        let isExpanded = expanded.contains(row.id)
        let preview = TrustDisplay.preview(row.item.value, limit: isExpanded ? .max : Self.valueLimit)
        Text(verbatim: preview.text).font(.callout.monospaced()).foregroundStyle(.secondary)
        if preview.isTruncated || isExpanded {
            Button(isExpanded ? "Show Less" : "Show All") {
                if isExpanded { expanded.remove(row.id) } else { expanded.insert(row.id) }
            }
            .buttonStyle(.link)
        }
    }

    private struct Row: Identifiable {
        let item: TrustItem
        var id: String { "\(item.file)\u{0}\(item.key)" }
    }

    private var rows: [Row] { status.items.map(Row.init) }

    private func approve() {
        isApproving = true
        failure = nil
        Task {
            do {
                switch try await app.trust.approve(status) {
                case .approved:
                    dismiss()
                case .changedSinceShown:
                    // Show what the repo asks for now, in this same sheet, so nothing is approved unseen.
                    if app.trust.needsReview(status.projectID), let fresh = app.trust.status(for: status.projectID) {
                        scene.trustReview = SceneModel.TrustReview(status: fresh, changedWhileReviewing: true)
                        isApproving = false
                    } else {
                        dismiss()
                    }
                }
            } catch {
                // Shown inside the sheet: an alert on the window under a presented sheet can be dropped.
                failure = UserMessage.text(for: error)
                isApproving = false
            }
        }
    }
}
