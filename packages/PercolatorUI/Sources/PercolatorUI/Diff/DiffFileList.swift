import PercolatorProtocol
import SwiftUI

/// The changed files of a session: status glyph, path, counts. Selecting a row selects its path.
public struct DiffFileList: View {
    let files: [DiffFileSummary]
    @Binding var selection: String?

    public init(files: [DiffFileSummary], selection: Binding<String?>) {
        self.files = files
        _selection = selection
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
    }
}
