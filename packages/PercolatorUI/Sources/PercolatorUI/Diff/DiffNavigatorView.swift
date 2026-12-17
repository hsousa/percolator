import PercolatorProtocol
import SwiftUI

/// The Diff tab's navigator (#1152): the changed files as a folder tree (`DiffTree`), folders with rolled-up counts,
/// viewed files dimmed with a check, the card on screen highlighted. A click on a file scrolls to its card.
struct DiffNavigatorView: View {
    /// The navigator's width (and the Files tab's sidebar).
    static let width: CGFloat = 260

    let tree: DiffTree
    @Binding var collapsedFolders: Set<String>
    /// The card on screen.
    let current: String?
    let isViewed: (DiffFileSummary) -> Bool
    let onPick: (String) -> Void
    let wantsFocus: Bool
    let onFocusGained: (() -> Void)?
    let onFocusRestored: (() -> Void)?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let rows = tree.rows(collapsed: collapsedFolders)
        ScrollViewReader { proxy in
            // No List selection: a pick is the row's own button (the highlight follows the card on screen, never a click).
            List(rows) { row in
                rowView(row).id(row.id)
            }
            .listStyle(.sidebar)
            .focused($focused)
            .onChange(of: focused) { _, isFocused in
                if isFocused { onFocusGained?() }
            }
            .onChange(of: current) { _, path in
                guard let path else { return }
                proxy.scrollTo("file:\(path)")
            }
            .task {
                if wantsFocus {
                    focused = true
                    onFocusRestored?()
                }
            }
        }
        .accessibilityIdentifier("diff-navigator")
    }

    @ViewBuilder
    private func rowView(_ row: DiffTree.Row) -> some View {
        switch row.kind {
        case .folder(let path):
            Button {
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
                    if collapsedFolders.contains(path) { collapsedFolders.remove(path) } else { collapsedFolders.insert(path) }
                }
            } label: {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(row.isCollapsed ? 0 : 90))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(verbatim: row.name).lineLimit(1)
                    Spacer(minLength: Spacing.s)
                    counts(additions: row.additions, deletions: row.deletions)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, indent(row.depth))
            .accessibilityIdentifier("diff-nav-folder-\(path)")
        case .file(let file):
            let viewed = isViewed(file)
            Button { onPick(file.path) } label: {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: DiffPresentation.symbol(for: file.status))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(verbatim: row.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: Spacing.s)
                    if viewed {
                        Image(systemName: "checkmark")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    if file.isBinary {
                        Text("binary", bundle: .module).font(.caption).foregroundStyle(.secondary)
                    } else {
                        counts(additions: file.additions, deletions: file.deletions)
                    }
                }
                .opacity(viewed ? 0.55 : 1)
                .padding(.leading, indent(row.depth) + 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(current == file.path ? RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.15)) : nil)
            .accessibilityLabel(Text(verbatim: row.name))
            .accessibilityValue(Self.value(for: file, viewed: viewed, onScreen: current == file.path))
            .accessibilityIdentifier("diff-nav-\(file.path)")
        }
    }

    /// The row's state words: status, Viewed, on screen.
    private static func value(for file: DiffFileSummary, viewed: Bool, onScreen: Bool) -> Text {
        var words = [String(localized: DiffPresentation.label(for: file.status))]
        if viewed { words.append(String(localized: "Viewed", bundle: #bundle)) }
        if onScreen { words.append(String(localized: "On screen", bundle: #bundle)) }
        return Text(verbatim: words.joined(separator: ", "))
    }

    private func indent(_ depth: Int) -> CGFloat { CGFloat(depth) * 12 }

    private func counts(additions: Int, deletions: Int) -> some View {
        HStack(spacing: Spacing.xs) {
            if additions > 0 { Text(verbatim: DiffMarks.count(additions, .added)).foregroundStyle(Color.diffAdded) }
            if deletions > 0 { Text(verbatim: DiffMarks.count(deletions, .removed)).foregroundStyle(Color.diffRemoved) }
        }
        .font(.caption.monospacedDigit())
        .fixedSize()
    }
}
