import PercolatorProtocol
import SwiftUI

/// The Diff tab's own bar (#1152, not the window toolbar): navigator toggle, the scope menu (#1154), `N files +A −D`,
/// `compared with <base>` (dropped when narrow), `X of N viewed` (a click goes to the next file not viewed) and Wrap Lines
/// (icon only when narrow).
struct DiffBar: View {
    /// Below this tab width the base is dropped and Wrap Lines shows as an icon.
    static let narrowWidth: CGFloat = 560

    let files: [DiffFileSummary]
    let base: String?
    let scopes: DiffSurfaceView.Scopes?
    @Binding var state: DiffReviewState
    let width: CGFloat
    let onNextNotViewed: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let narrow = width < Self.narrowWidth
        let totals = DiffPresentation.totals(files)
        let shown = state.navigatorMode(width: width) != .hidden
        HStack(spacing: Spacing.s) {
            Button {
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { state.toggleNavigator(width: width) }
            } label: {
                Image(systemName: "sidebar.left")
            }
            .buttonStyle(.borderless)
            .help(Text(shown ? "Hide Files" : "Show Files", bundle: .module))
            .accessibilityLabel(Text(shown ? "Hide Files" : "Show Files", bundle: .module))
            .accessibilityIdentifier("diff-navigator-toggle")

            if let scopes {
                DiffScopeMenu(choice: $state.scope, commits: scopes.commits, truncated: scopes.truncated, offersSession: state.offersSession)
            }

            Text(verbatim: DiffPresentation.fileCount(files.count))
                .fontWeight(.semibold)
                .accessibilityIdentifier("diff-file-count")
            HStack(spacing: Spacing.xs) {
                Text(verbatim: DiffMarks.count(totals.additions, .added)).foregroundStyle(Color.diffAdded)
                Text(verbatim: DiffMarks.count(totals.deletions, .removed)).foregroundStyle(Color.diffRemoved)
            }
            .monospacedDigit()
            if !narrow, let base {
                Text("compared with \(base)", bundle: .module)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: Spacing.s)
            Button(action: onNextNotViewed) {
                Text(verbatim: DiffPresentation.viewedProgress(viewed: state.viewedCount(in: files), total: files.count))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(Text("Go to the next file not viewed", bundle: .module))
            .fixedSize()
            .accessibilityIdentifier("diff-viewed-progress")
            Toggle(isOn: $state.wrapLines) {
                if narrow {
                    Image(systemName: "arrow.turn.down.left")
                        .accessibilityLabel(Text("Wrap Lines", bundle: .module))
                } else {
                    Label { Text("Wrap Lines", bundle: .module) } icon: { Image(systemName: "arrow.turn.down.left") }
                }
            }
            .toggleStyle(.button)
            .help(Text("Wrap Lines", bundle: .module))
            .fixedSize()
            .accessibilityIdentifier("diff-wrap-lines")
        }
        .font(.callout)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
    }
}
