import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The diff tab: the changed files on the left, the selected file's diff on the right. Read-only. The caller hands it the
/// shared `DiffSession` (`DiffSessionRegistry`).
public struct DiffSurfaceView: View {
    let session: DiffSession
    let wantsFocus: Bool
    let onFocusGained: (() -> Void)?
    /// Used when the caller passes no `selection` (previews, layout tests).
    @State private var ownSelection: String?
    private let externalSelection: Binding<String?>?
    @State private var restore = FocusRestoreOnce()

    /// `selection`: the window's selected file (Open in Diff preselects one); nil keeps it in the view.
    public init(session: DiffSession, selection: Binding<String?>? = nil, wantsFocus: Bool = false, onFocusGained: (() -> Void)? = nil) {
        self.session = session
        externalSelection = selection
        self.wantsFocus = wantsFocus
        self.onFocusGained = onFocusGained
    }

    public var body: some View {
        Group {
            switch session.phase {
            case .unavailable(let reason):
                DiffUnavailable(title: "No Diff", symbol: "plusminus.circle", description: Text(verbatim: reason))
                    .accessibilityIdentifier("diff-unavailable")
            case .loading where session.summary == nil:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            default:
                content
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diff-surface")
    }

    @ViewBuilder
    private var content: some View {
        let files = session.summary?.files ?? []
        if files.isEmpty {
            DiffUnavailable(title: "No Changes", symbol: "checkmark.circle", description: baseDescription)
                .accessibilityIdentifier("diff-empty")
        } else {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    DiffFileList(files: files, selection: selection, wantsFocus: restore.isPending(wanted: wantsFocus), onFocusGained: onFocusGained,
                                 onFocusRestored: { restore.spend() }).frame(width: DiffFileList.width)
                    if session.summary?.truncated == true {
                        Text("Showing the first files only.", bundle: .module).font(.caption).foregroundStyle(.secondary)
                            .padding(Spacing.m).accessibilityIdentifier("diff-truncated")
                    }
                }
                Divider()
                detail(files: files)
            }
            .onChange(of: files.map(\.path), initial: true) { _, paths in
                let kept = Self.keptSelection(selection.wrappedValue, among: paths)
                if kept != selection.wrappedValue { selection.wrappedValue = kept }
            }
        }
    }

    private var selection: Binding<String?> { externalSelection ?? $ownSelection }

    /// A selection among the changed files (one Open in Diff asked for) stays; anything else falls back to the first.
    static func keptSelection(_ selection: String?, among paths: [String]) -> String? {
        if let selection, paths.contains(selection) { return selection }
        return paths.first
    }

    @ViewBuilder
    private func detail(files: [DiffFileSummary]) -> some View {
        if let path = selection.wrappedValue, let entry = files.first(where: { $0.path == path }) {
            Group {
                if let file = session.files[path], file.hash == entry.hash {
                    DiffFileView(file: file).id(file.path)
                } else if let failure = session.failure {
                    DiffUnavailable(title: "Can't Load This Diff", symbol: "exclamationmark.triangle", description: Text(verbatim: failure))
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .task(id: "\(path)|\(entry.hash)") { await session.load(path) }
        } else {
            DiffUnavailable(title: "Select a File", symbol: "doc.text")
        }
    }

    private var baseDescription: Text? {
        session.summary?.base.map { Text("Compared with \($0).", bundle: .module) }
    }
}
