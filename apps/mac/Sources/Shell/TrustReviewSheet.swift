import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Lists what a repo asks Percolator to run. It holds the status the person was shown, so an approval names exactly
/// that fingerprint; the daemon refuses it if the repo has changed since.
struct TrustReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let status: ProjectTrustStatus
    let changedWhileReviewing: Bool
    /// The session whose workspace `status` judged (#1271): approval and file reads go to that checkout.
    let sessionID: SessionID?
    let scene: SceneModel
    let host: HostScope
    @State private var isApproving = false
    @State private var failure: String?
    @State private var expanded: Set<String> = []
    /// The Claude files whose contents or changes are open.
    @State private var openFiles: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let valueLimit = 200

    private var subject: TrustReviewText.Subject { TrustReviewText.subject(of: status.items) }
    private var commands: [Row] { rows.filter { !$0.item.isClaudeFile } }
    private var files: [Row] { rows.filter(\.item.isClaudeFile) }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text(TrustReviewText.title(subject)).font(.headline).accessibilityIdentifier("trust-title")
            Text(TrustReviewText.intro(subject, state: status.state))
                .accessibilityIdentifier(status.state == .changed ? "trust-changed-note" : "trust-intro")
            if changedWhileReviewing {
                Text(TrustReviewText.staleNote(subject))
                    .foregroundStyle(.statusWaiting)
                    .accessibilityIdentifier("trust-stale-note")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    if !commands.isEmpty {
                        section(TrustReviewText.commandsHeader(), show: subject == .both) {
                            ForEach(commands) { commandRow($0) }
                        }
                    }
                    if !files.isEmpty {
                        section(TrustReviewText.filesHeader(), show: subject == .both) {
                            ForEach(files) { fileRow($0) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 120, maxHeight: 520)
            .fixedSize(horizontal: false, vertical: true)
            if let hash = status.hash {
                Text(verbatim: "Fingerprint \(hash.prefix(12))").font(.caption.monospaced()).foregroundStyle(.tertiary)
            }
            if let failure {
                Text(verbatim: failure).foregroundStyle(.statusError).accessibilityIdentifier("trust-error")
            }
            HStack {
                Spacer()
                Button("Not Now") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(TrustReviewText.approveButton(subject)) { approve() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isApproving || status.hash == nil)
                    .accessibilityIdentifier("trust-approve")
            }
        }
        .padding(Spacing.xl)
        .frame(width: 640)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trust-review")
    }

    @ViewBuilder
    private func section(_ title: String, show: Bool, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            if show { Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary) }
            rows()
        }
    }

    private func commandRow(_ row: Row) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            // Repo-controlled strings: verbatim, with control and bidi characters made visible.
            Text(verbatim: TrustDisplay.visible(row.item.key)).font(.callout.monospaced())
            valueText(row)
            Text(verbatim: TrustDisplay.visible(row.item.file)).font(.caption).foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trust-item-\(row.item.key)")
    }

    /// A Claude project file: what it is and controls, what declining means, and its contents or changes on demand.
    private func fileRow(_ row: Row) -> some View {
        let file = row.item.file
        let isOpen = openFiles.contains(file)
        return VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(alignment: .firstTextBaseline) {
                Text(TrustReviewText.fileName(file)).font(.callout.weight(.semibold))
                Text(verbatim: file).font(.caption.monospaced()).foregroundStyle(.tertiary)
                Spacer()
                if TrustReviewText.unapprovable(row.item) == nil {
                    Button(isOpen ? TrustReviewText.hideButton() : TrustReviewText.showButton()) {
                        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
                            if isOpen { openFiles.remove(file) } else { openFiles.insert(file) }
                        }
                    }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("trust-file-toggle-\(file)")
                }
            }
            Text(TrustReviewText.fileControls(file)).font(.callout).foregroundStyle(.secondary)
            if let reason = TrustReviewText.unapprovable(row.item) {
                Text(reason).font(.callout).foregroundStyle(.statusWaiting).accessibilityIdentifier("trust-file-unapprovable-\(file)")
            } else {
                Text(TrustReviewText.notNow()).font(.caption).foregroundStyle(.secondary)
            }
            if let fingerprint = TrustReviewText.fingerprint(row.item) {
                Text(fingerprint).font(.caption.monospaced()).foregroundStyle(.tertiary)
            }
            if isOpen {
                TrustFileView(file: file) { [trust = host.trust, projectID = status.projectID, sessionID] in
                    try await trust.file(file, of: projectID, session: sessionID)
                }
                // A status refreshed in place (`changedWhileReviewing`) with a new value re-reads the file, so what is
                // shown is never older than what the approve button names.
                .id(row.item.value)
                .transition(.opacity)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trust-file-row-\(file)")
    }

    @ViewBuilder
    private func valueText(_ row: Row) -> some View {
        let isExpanded = expanded.contains(row.id)
        let preview = TrustDisplay.preview(row.item.value, limit: isExpanded ? .max : Self.valueLimit)
        Text(verbatim: preview.text).font(.callout.monospaced()).foregroundStyle(.secondary)
        if preview.isTruncated || isExpanded {
            Button(isExpanded ? "Show Less" : "Show All") {
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
                    if isExpanded { expanded.remove(row.id) } else { expanded.insert(row.id) }
                }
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
                switch try await host.trust.approve(status, session: sessionID) {
                case .approved:
                    dismiss()
                case .changedSinceShown:
                    // Show what the repo asks for now, in this same sheet, so nothing is approved unseen.
                    let scope = TrustScope(projectID: status.projectID, sessionID: sessionID)
                    if host.trust.needsReview(scope), let fresh = host.trust.status(for: scope) {
                        scene.trustReview = SceneModel.TrustReview(status: fresh, changedWhileReviewing: true, sessionID: sessionID)
                        isApproving = false
                    } else {
                        dismiss()
                    }
                }
            } catch {
                // Shown inside the sheet: an alert on the window under a presented sheet can be dropped.
                failure = ErrorMessage.text(for: error)
                isApproving = false
            }
        }
    }
}

extension SceneModel {
    struct TrustReview: Identifiable {
        /// What the person is shown, and therefore what an approval names.
        let status: ProjectTrustStatus
        /// The repo's commands changed while the person was reviewing an earlier version.
        var changedWhileReviewing = false
        /// The session whose workspace's Claude files `status` judged (#1271); nil = the project root.
        var sessionID: SessionID?
        var id: ProjectID { status.projectID }
    }
}
