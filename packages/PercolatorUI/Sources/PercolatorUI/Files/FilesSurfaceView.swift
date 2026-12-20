import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The Files tab (#226): filter and tree on the left (as the Diff navigator), the selected file's preview on the right.
/// Read-only. The caller owns the window's `FileTreeModel` (and its `start`/`stop`) and the actions that leave the surface.
public struct FilesSurfaceView: View {
    public struct Actions {
        public var openInDiff: (String) -> Void
        public var copyPath: (String) -> Void
        /// Nil where the files aren't on this device (a remote host).
        public var reveal: ((String) -> Void)?

        public init(openInDiff: @escaping (String) -> Void, copyPath: @escaping (String) -> Void, reveal: ((String) -> Void)?) {
            self.openInDiff = openInDiff
            self.copyPath = copyPath
            self.reveal = reveal
        }
    }

    let model: FileTreeModel
    let actions: Actions

    public init(model: FileTreeModel, actions: Actions) {
        self.model = model
        self.actions = actions
    }

    public var body: some View {
        Group {
            if case .unavailable(let reason) = model.files.phase {
                DiffUnavailable(title: "No Files", symbol: "folder.badge.questionmark", description: Text(verbatim: reason))
                    .accessibilityIdentifier("files-unavailable")
            } else {
                HStack(spacing: 0) {
                    // Its own view: filter, tree and mark changes don't re-evaluate the preview.
                    // As the Diff navigator's width, but half the pane when that is less (#784): a fixed width spilled
                    // out of a narrow side region, over the main column. The stack offers it half, the preview the rest.
                    FilesSidebar(model: model).frame(minWidth: 0, maxWidth: DiffNavigatorView.width)
                    Divider()
                    FilePreviewView(
                        preview: model.preview, isChanged: FilePresentation.header(for: model.preview).map { model.isChanged($0.path) } ?? false,
                        actions: actions, onRetry: { [model] in model.retryPreview() }
                    )
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("files-surface")
    }
}

/// The filter field and, below it, the tree or the filter's results (`FilePresentation.sidebar`).
private struct FilesSidebar: View {
    @Bindable var model: FileTreeModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let content = FilePresentation.sidebar(
            filter: model.filter, isSearching: model.isSearching, results: model.results, searchError: model.searchError,
            rootFailure: model.rootFailure, rootLoaded: model.files.listings[""] != nil
        ) { model.rows }
        VStack(spacing: 0) {
            TextField(text: $model.filter, prompt: Text("Filter files", bundle: .module)) { Text("Filter files", bundle: .module) }
                .textFieldStyle(.roundedBorder)
                .padding(Spacing.s)
                .accessibilityIdentifier("files-filter")
            switch content {
            case let .tree(rows, rootFailure):
                if let rootFailure { rootFailureBanner(rootFailure) }
                tree(rows)
            case .treeLoading:
                DelayedProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .treeFailure(let message):
                FilesPlaceholderView(
                    placeholder: .init(title: "Can't List Files", symbol: "exclamationmark.triangle", description: message, id: "files-tree-error", retry: true),
                    retryID: "files-tree-retry", onRetry: retryRoot
                )
            case .treeEmpty:
                FilesPlaceholderView(placeholder: .init(title: "No Files", symbol: "folder", description: nil, id: "files-tree-empty", retry: false))
            case .searching:
                DelayedProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityIdentifier("files-results-searching")
            case let .results(paths, truncated):
                results(paths, truncated: truncated)
            case .noMatches:
                FilesPlaceholderView(
                    placeholder: .init(title: "No Matching Files", symbol: "magnifyingglass", description: nil, id: "files-results-empty", retry: false)
                )
            case .searchError(let message):
                Text(verbatim: message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(Spacing.m)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .accessibilityIdentifier("files-results-error")
            }
        }
    }

    private func retryRoot() { Task { await model.retry("") } }

    /// The root's newest re-list failed: its old children still show below.
    private func rootFailureBanner(_ message: String) -> some View {
        HStack(spacing: Spacing.s) {
            Text(verbatim: message).font(.caption).foregroundStyle(.secondary).lineLimit(2).accessibilityIdentifier("files-tree-error")
            Spacer(minLength: 0)
            Button(String(localized: "Retry", bundle: .module), action: retryRoot)
                .controlSize(.small)
                .accessibilityIdentifier("files-tree-retry")
        }
        .padding(.horizontal, Spacing.m)
        .padding(.bottom, Spacing.s)
    }

    private func tree(_ rows: [FileTreeModel.Row]) -> some View {
        List(selection: Binding(get: { model.selection }, set: { model.choose($0) })) {
            ForEach(rows) { row in
                if row.isTruncationNote {
                    FileTreeRow.TruncationNote(row: row).selectionDisabled()
                } else {
                    // Folders only expand (a click anywhere on the line): never selected, so ↑/↓ move between files.
                    FileTreeRow(row: row, onToggle: { model.toggleNow(row.path) }, onRetry: { Task { await model.retry(row.path) } })
                        .tag(row.path)
                        .selectionDisabled(FilePresentation.isToggleable(row))
                }
            }
        }
        .listStyle(.sidebar)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.expanded)
        .accessibilityIdentifier("files-tree")
    }

    private func results(_ paths: [String], truncated: Bool) -> some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { model.selection }, set: { path in
                if let path { model.chooseResult(path) }
            })) {
                ForEach(paths, id: \.self) { path in
                    let parts = FilePresentation.resultParts(path)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: parts.name).lineLimit(1)
                        if let folder = parts.folder {
                            Text(verbatim: folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                        }
                    }
                    .tag(path)
                    // `.combine` gives a List row an empty label (#208): spelled out instead.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: FilePresentation.resultLabel(path)))
                    .accessibilityIdentifier("files-result-\(path)")
                }
            }
            .listStyle(.sidebar)
            .accessibilityIdentifier("files-results")
            if truncated {
                Text(verbatim: FilePresentation.resultsTruncatedText())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(Spacing.m)
                    .accessibilityIdentifier("files-results-truncated")
            }
        }
    }
}
