import PercolatorClient
import SwiftUI

/// One row of the Files tree: disclosure (folders), icon, name, M/A/D mark; greyed when ignored, struck through when
/// deleted in the diff; a folder that couldn't be listed says so with Retry.
public struct FileTreeRow: View {
    /// Points each depth level indents.
    static let indent: CGFloat = TreeRowGeometry.files().indent
    /// The disclosure chevron's column (an empty one for leaves, so names line up).
    static let disclosureWidth: CGFloat = TreeRowGeometry.files().disclosureWidth

    let row: FileTreeModel.Row
    let onToggle: () -> Void
    let onRetry: () -> Void
    /// `.increased` on a selected row in a focused list (accent fill): the coloured mark switches to the text colour.
    @Environment(\.backgroundProminence) private var prominence
    /// The icon's square slot; scales with Dynamic Type on iOS.
    @ScaledMetric(relativeTo: .body) private var slot = BaseTokens.markSlot

    public init(row: FileTreeModel.Row, onToggle: @escaping () -> Void, onRetry: @escaping () -> Void) {
        self.row = row
        self.onToggle = onToggle
        self.onRetry = onRetry
    }

    private func style(_ tone: FilePresentation.RowTone, mark: FileTreeModel.Mark? = nil) -> AnyShapeStyle {
        switch tone {
        case .accent: AnyShapeStyle(Color.accentColor)
        case .primary: AnyShapeStyle(.primary)
        case .secondary: AnyShapeStyle(.secondary)
        case .mark: AnyShapeStyle(mark.map(FilePresentation.markColor) ?? .secondary)
        case .onSelection: AnyShapeStyle(.primary)
        }
    }

    public var body: some View {
        let toggles = FilePresentation.isToggleable(row)
        let geometry = TreeRowGeometry.files(slot: slot)
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.s) {
                if row.kind == .dir {
                    // A mouse click lands on the line's tap below (one toggle, chevron or not); VoiceOver still presses it.
                    Button(action: onToggle) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                            .frame(width: Self.disclosureWidth)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
                    .accessibilityLabel(toggleLabel)
                    .accessibilityIdentifier("files-toggle-\(row.path)")
                } else {
                    Color.clear.frame(width: Self.disclosureWidth, height: 1)
                }
                Image(systemName: FilePresentation.symbol(for: row))
                    .foregroundStyle(style(FilePresentation.iconTone(for: row)))
                    .treeIconSlot(geometry)
                    .accessibilityHidden(true)
                Text(verbatim: row.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .strikethrough(row.isDeleted)
                    .foregroundStyle(style(FilePresentation.textTone(for: row)))
                    .accessibilityIdentifier("files-row-\(row.path)")
                    .accessibilityValue(FilePresentation.accessibilityValue(for: row))
                    .accessibilityActions {
                        if toggles { Button(action: onToggle) { toggleLabel } }
                    }
                if row.isLoading { ProgressView().controlSize(.mini) }
                Spacer(minLength: Spacing.s)
                if let mark = row.mark {
                    // Decorative: the name's accessibility value says it in words.
                    Text(verbatim: mark.rawValue)
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(style(FilePresentation.markTone(prominent: prominence == .increased), mark: mark))
                        .help(FilePresentation.markLabel(mark))
                        .accessibilityHidden(true)
                }
            }
            // A folder's whole line toggles it (the host makes folder rows unselectable). Not the failure line below (its
            // Retry would toggle too). Indented here so the indent is part of the line.
            .padding(.leading, geometry.leading(depth: row.depth))
            .contentShape(.rect)
            .simultaneousGesture(TapGesture().onEnded(onToggle), isEnabled: toggles)
            if let failure = row.failure {
                HStack(spacing: Spacing.s) {
                    Text(verbatim: failure).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Button(String(localized: "Retry", bundle: .module), action: onRetry)
                        .controlSize(.small)
                        .accessibilityIdentifier("files-retry-\(row.path)")
                }
                .padding(.leading, geometry.nameInset(depth: row.depth))
            }
        }
        .opacity(row.ignored ? 0.7 : 1)
    }

    private var toggleLabel: Text {
        Text(row.isExpanded ? "Collapse \(row.name)" : "Expand \(row.name)", bundle: .module)
    }

    /// The last row of a folder listed only in part (`Row.isTruncationNote`): says so, lined up with its entries' names.
    struct TruncationNote: View {
        let row: FileTreeModel.Row
        @ScaledMetric(relativeTo: .body) private var slot = BaseTokens.markSlot

        var body: some View {
            Text(verbatim: FilePresentation.listingTruncatedText())
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, TreeRowGeometry.files(slot: slot).nameInset(depth: row.depth))
                .accessibilityIdentifier(FilePresentation.truncationNoteID(row))
        }
    }
}
