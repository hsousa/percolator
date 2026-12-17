import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// One changed file's diff as a lone card (#1158): a Preview tab's Changes. Same body as the file's Diff tab card
/// (`DiffCardBody`: hunks, an image's before/after); what the daemon sent no hunks for says why
/// (`FilePreviewPresentation.changesBody`).
struct DiffFileChangesView: View {
    let source: any DiffSource
    let file: DiffFileSummary

    private static let radius = BaseTokens.cardCornerRadius

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                Rectangle().fill(BaseTokens.hairline).frame(height: 1).accessibilityHidden(true)
                switch FilePreviewPresentation.changesBody(file) {
                case .card:
                    DiffCardBody(source: source, summary: file, wrapLines: false)
                case .binarySize:
                    note(Text("Binary file: no lines to compare.", bundle: .module))
                case .tooLarge:
                    note(Text(verbatim: DiffCollapseReason.tooLarge.label))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Self.radius))
            .overlay { RoundedRectangle(cornerRadius: Self.radius).strokeBorder(BaseTokens.hairline) }
            .padding(Spacing.s)
            .background(alignment: .topLeading) { DiffWheelRouter().frame(width: 0, height: 0) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("preview-changes")
    }

    private var header: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: DiffPresentation.symbol(for: file.status))
                .foregroundStyle(.secondary)
            Text(DiffPresentation.label(for: file.status))
            DiffCardCounts(source: source, file: file)
            Spacer(minLength: Spacing.s)
            if let base = source.summary?.base {
                Text("Compared with \(base).", bundle: .module)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .font(.callout)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("preview-changes-header")
    }

    private func note(_ text: Text) -> some View {
        text
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(Spacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("preview-changes-note")
    }
}
