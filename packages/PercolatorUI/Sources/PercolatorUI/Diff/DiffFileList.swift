import PercolatorProtocol
import SwiftUI

/// The changed files of a session: status glyph, path, counts. Selecting a row selects its path.
public struct DiffFileList: View {
    /// The list's width beside a file (Diff and Files).
    static let width: CGFloat = 260

    let files: [DiffFileSummary]
    @Binding var selection: String?
    let wantsFocus: Bool
    let onFocusGained: (() -> Void)?
    /// Called once the restore ran, so the owner does not ask again when the list is rebuilt.
    let onFocusRestored: (() -> Void)?
    @FocusState private var focused: Bool

    public init(
        files: [DiffFileSummary], selection: Binding<String?>, wantsFocus: Bool = false, onFocusGained: (() -> Void)? = nil,
        onFocusRestored: (() -> Void)? = nil
    ) {
        self.files = files
        _selection = selection
        self.wantsFocus = wantsFocus
        self.onFocusGained = onFocusGained
        self.onFocusRestored = onFocusRestored
    }

    public var body: some View {
        List(files, selection: $selection) { file in
            HStack(spacing: Spacing.m) {
                Image(systemName: DiffPresentation.symbol(for: file.status))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text(DiffPresentation.label(for: file.status)))
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: (file.path as NSString).lastPathComponent).lineLimit(1)
                    let folder = (file.path as NSString).deletingLastPathComponent
                    if !folder.isEmpty {
                        Text(verbatim: folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                }
                Spacer(minLength: Spacing.s)
                Text(verbatim: DiffPresentation.counts(file)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .tag(file.path)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("diff-file-\(file.path)")
        }
        .listStyle(.sidebar)
        .focused($focused)
        .onChange(of: focused) { _, isFocused in
            if isFocused { onFocusGained?() }
        }
        .task {
            if wantsFocus {
                focused = true
                onFocusRestored?()
            }
        }
    }
}

/// A focus restore that happens once per appearance of a surface: later rebuilds of its views (the list vanishing when
/// the diff empties and coming back) must not take focus from whatever the person moved to meanwhile.
struct FocusRestoreOnce: Equatable {
    private(set) var spent = false

    /// Whether a view that wants focus should take it now.
    func isPending(wanted: Bool) -> Bool { wanted && !spent }

    mutating func spend() { spent = true }
}
