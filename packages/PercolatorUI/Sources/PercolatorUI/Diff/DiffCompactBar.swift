import PercolatorProtocol
import SwiftUI

/// The Diff tab's bar at compact width (#441, iPhone): ≡ opens the navigator sheet, the scope menu, `N files +A −D`, and a
/// ⋯ menu with Wrap Lines and Next File Not Viewed. Every control is a 44 pt touch target.
struct DiffCompactBar: View {
    let files: [DiffFileSummary]
    let scopes: DiffSurfaceView.Scopes?
    @Binding var state: DiffReviewState
    let onShowFiles: () -> Void
    let onNextNotViewed: () -> Void

    var body: some View {
        let totals = DiffPresentation.totals(files)
        HStack(spacing: Spacing.s) {
            Button(action: onShowFiles) {
                Image(systemName: "list.bullet.indent")
                    .frame(minWidth: DiffSurfaceLayout.touchTarget, minHeight: DiffSurfaceLayout.touchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(Text("Show Files", bundle: .module))
            .accessibilityLabel(Text("Show Files", bundle: .module))
            .accessibilityIdentifier("diff-navigator-toggle")

            if let scopes {
                DiffScopeMenu(choice: $state.scope, commits: scopes.commits, truncated: scopes.truncated)
                    .layoutPriority(-1)
            }

            Text(verbatim: DiffPresentation.fileCount(files.count))
                .fontWeight(.semibold)
                .lineLimit(1)
                .fixedSize()
                .accessibilityIdentifier("diff-file-count")
            HStack(spacing: Spacing.xs) {
                Text(verbatim: "+\(totals.additions)").foregroundStyle(Color.diffAdded)
                Text(verbatim: "−\(totals.deletions)").foregroundStyle(Color.diffRemoved)
            }
            .monospacedDigit()
            .fixedSize()
            Spacer(minLength: Spacing.s)
            Menu {
                Toggle(isOn: $state.wrapLines) {
                    Label { Text("Wrap Lines", bundle: .module) } icon: { Image(systemName: "arrow.turn.down.left") }
                }
                .accessibilityIdentifier("diff-wrap-lines")
                Button(action: onNextNotViewed) {
                    Label {
                        Text("Next File Not Viewed", bundle: .module)
                        Text(verbatim: DiffPresentation.viewedProgress(viewed: state.viewedCount(in: files), total: files.count))
                    } icon: {
                        Image(systemName: "arrow.down.to.line")
                    }
                }
                .accessibilityIdentifier("diff-next-not-viewed")
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(minWidth: DiffSurfaceLayout.touchTarget, minHeight: DiffSurfaceLayout.touchTarget)
                    .contentShape(Rectangle())
            }
            .help(Text("More", bundle: .module))
            .accessibilityLabel(Text("More", bundle: .module))
            .accessibilityIdentifier("diff-more-menu")
        }
        .font(.callout)
        .padding(.horizontal, Spacing.s)
    }
}

/// The navigator as a sheet at compact width (#441): the same tree as the Mac's, `X of N viewed` and a close button on
/// top; a pick closes it and the cards go to the file.
struct DiffNavigatorSheet: View {
    let tree: DiffTree
    let files: [DiffFileSummary]
    @Binding var state: DiffReviewState
    let current: String?
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DiffNavigatorView(
                tree: tree,
                collapsedFolders: $state.collapsedFolders,
                current: current,
                isViewed: { state.isViewed($0) },
                onPick: onPick,
                wantsFocus: false,
                onFocusGained: nil,
                onFocusRestored: nil
            )
            .navigationTitle(Text("Files", bundle: .module))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Label {
                        Text(verbatim: DiffPresentation.viewedProgress(viewed: state.viewedCount(in: files), total: files.count))
                    } icon: {
                        Image(systemName: "checkmark")
                    }
                    .labelStyle(.titleAndIcon)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("diff-viewed-progress")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .help(Text("Close", bundle: .module))
                        .accessibilityLabel(Text("Close", bundle: .module))
                        .accessibilityIdentifier("diff-navigator-close")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
