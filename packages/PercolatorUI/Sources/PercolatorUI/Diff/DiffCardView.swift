import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A card's header (#1152): chevron, status glyph, name, folder (cut from its head), counts, the reason it starts
/// collapsed with Show Diff, Viewed and Open. Pinned under the bar while its card's body scrolls (a section header).
struct DiffCardHeader: View {
    let source: any DiffSource
    let file: DiffFileSummary
    let isCollapsed: Bool
    let isViewed: Bool
    let canExpand: Bool
    /// Shown only while the card is collapsed.
    let reason: DiffCollapseReason?
    /// `true`: Option was held (every card follows).
    let onToggle: (Bool) -> Void
    let onViewed: @MainActor @Sendable (Bool) -> Void
    let onOpen: (() -> Void)?

    var body: some View {
        HStack(spacing: Spacing.s) {
            Button {
                onToggle(PlatformServices.optionKeyDown)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .disabled(!canExpand)
            .help(Text(isCollapsed ? "Show Diff (⌥-click: every file)" : "Hide Diff (⌥-click: every file)", bundle: .module))
            .accessibilityLabel(Text(isCollapsed ? "Show Diff" : "Hide Diff", bundle: .module))
            .accessibilityIdentifier("diff-card-toggle-\(file.path)")

            Image(systemName: DiffPresentation.symbol(for: file.status))
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text(DiffPresentation.label(for: file.status)))
            Text(verbatim: DiffPresentation.name(of: file.path))
                .fontWeight(.semibold)
                .lineLimit(1)
                .layoutPriority(2)
            if let folder = DiffPresentation.folder(of: file.path) {
                Text(verbatim: folder)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            DiffCardCounts(source: source, file: file).layoutPriority(1)
            Spacer(minLength: Spacing.s)
            if isCollapsed, let reason {
                Text(verbatim: reason.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Spacing.xs)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityIdentifier("diff-card-reason-\(file.path)")
                if reason.offersShowDiff {
                    Button(String(localized: "Show Diff", bundle: .module)) { onToggle(false) }
                        .linkButtonStyle()
                        .font(.caption)
                        .fixedSize()
                        .accessibilityIdentifier("diff-card-show-\(file.path)")
                }
            }
            Toggle(isOn: Binding(get: { isViewed }, set: onViewed)) {
                Text("Viewed", bundle: .module).font(.caption)
            }
            .checkboxToggleStyle()
            .fixedSize()
            .accessibilityIdentifier("diff-card-viewed-\(file.path)")
            if let onOpen {
                Button(action: onOpen) {
                    Image(systemName: "arrow.up.forward.square")
                }
                .buttonStyle(.borderless)
                .help(Text("Open in Preview", bundle: .module))
                .accessibilityLabel(Text("Open in Preview", bundle: .module))
                .accessibilityIdentifier("diff-card-open-\(file.path)")
            }
        }
        .font(.callout)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .background(.background)
        .opacity(isViewed ? 0.75 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diff-card-\(file.path)")
    }
}

/// A card's +/− counts; a binary's size change (#1153), or "binary" for an image (its card shows both sides).
struct DiffCardCounts: View {
    let source: any DiffSource
    let file: DiffFileSummary

    var body: some View {
        if file.isBinary && !DiffBlobPresentation.isImage(path: file.path) {
            DiffBinarySize(source: source, summary: file)
        } else if file.isBinary {
            Text("binary", bundle: .module).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        } else {
            HStack(spacing: Spacing.xs) {
                if file.additions > 0 { Text(verbatim: "+\(file.additions)").foregroundStyle(Color.diffAdded) }
                if file.deletions > 0 { Text(verbatim: "−\(file.deletions)").foregroundStyle(Color.diffRemoved) }
            }
            .font(.caption.monospacedDigit())
            .fixedSize()
        }
    }
}

/// A card's body: a binary image's before/after (#1153), else the file's hunks once loaded (asked for as the card nears the screen, again when its hash changes),
/// else a spinner or why it couldn't load.
struct DiffCardBody: View {
    let source: any DiffSource
    let summary: DiffFileSummary
    let wrapLines: Bool

    var body: some View {
        if summary.isBinary && DiffBlobPresentation.isImage(path: summary.path) {
            DiffImageCard(source: source, summary: summary)
        } else {
            hunks
        }
    }

    private var hunks: some View {
        Group {
            if let file = source.files[summary.path], file.hash == summary.hash {
                DiffFileView(file: file, wrapLines: wrapLines)
            } else if let failure = source.failure {
                Label { Text(verbatim: failure) } icon: { Image(systemName: "exclamationmark.triangle") }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(Spacing.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .padding(Spacing.m)
                    .frame(maxWidth: .infinity)
            }
        }
        .task(id: "\(summary.path)|\(summary.hash)") { await source.load(summary.path) }
    }
}
