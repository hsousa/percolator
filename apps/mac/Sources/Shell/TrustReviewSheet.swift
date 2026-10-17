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
    let scene: SceneModel
    @State private var isApproving = false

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
            List(rows) { row in
                VStack(alignment: .leading, spacing: 2) {
                    // Repo-controlled strings: verbatim, never interpreted as markup or links.
                    Text(verbatim: row.item.key).font(.callout.monospaced())
                    Text(verbatim: row.item.value).font(.callout.monospaced()).foregroundStyle(.secondary)
                    Text(verbatim: row.item.file).font(.caption).foregroundStyle(.tertiary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("trust-item-\(row.item.key)")
            }
            .frame(minHeight: 120)
            if let hash = status.hash {
                Text(verbatim: "Fingerprint \(hash.prefix(12))").font(.caption.monospaced()).foregroundStyle(.tertiary)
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

    private struct Row: Identifiable {
        let item: TrustItem
        var id: String { "\(item.file)\u{0}\(item.key)" }
    }

    private var rows: [Row] { status.items.map(Row.init) }

    private func approve() {
        isApproving = true
        Task {
            do {
                if try await app.trust.approve(status) == .changedSinceShown {
                    scene.errorMessage = "The repo's commands changed while you were reviewing them. Review them again."
                }
                dismiss()
            } catch {
                scene.errorMessage = UserMessage.text(for: error)
                isApproving = false
            }
        }
    }
}
