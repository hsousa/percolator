import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A card's header (#1152): chevron, status mark, name, folder (cut from its head), counts, the reason it starts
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
    /// Copies the file's path (compact long-press menu); nil: no such row.
    var onCopyPath: (() -> Void)?
    var layout: DiffSurfaceLayout = .standard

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

            FileStatusMark(DiffMarks.status(file.status), announces: true)
            Text(verbatim: DiffPresentation.name(of: file.path))
                .fontWeight(.semibold)
                .lineLimit(1)
                .layoutPriority(2)
            if layout.showsFolder, let folder = DiffPresentation.folder(of: file.path) {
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
            .viewedToggleStyle(layout: layout)
            .fixedSize()
            .accessibilityIdentifier("diff-card-viewed-\(file.path)")
            if let onOpen, layout.showsOpen(collapsed: isCollapsed) {
                Button(action: onOpen) {
                    Image(systemName: "arrow.up.forward.square")
                }
                .buttonStyle(.borderless)
                .help(Text("Open in Preview", bundle: .module))
                .accessibilityLabel(Text("Open in Preview", bundle: .module))
                .accessibilityIdentifier("diff-card-open-\(file.path)")
            }
        }
        .font(layout == .compact ? .body : .callout)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .frame(minHeight: layout.headerMinHeight)
        .modifier(CompactHeader(enabled: layout == .compact, onTap: { if canExpand { onToggle(false) } }, items: { menu }))
        .background(.background)
        .opacity(isViewed ? 0.75 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diff-card-\(file.path)")
    }

    /// The compact long-press menu (`DiffCardMenu`).
    @ViewBuilder private var menu: some View {
        ForEach(DiffCardMenu.items(isViewed: isViewed, canOpen: onOpen != nil, canCopyPath: onCopyPath != nil), id: \.self) { item in
            switch item {
            case .open:
                Button { onOpen?() } label: { Label { Text("Open in Preview", bundle: .module) } icon: { Image(systemName: "arrow.up.forward.square") } }
            case .markViewed:
                Button { onViewed(true) } label: { Label { Text("Mark as Viewed", bundle: .module) } icon: { Image(systemName: "checkmark.square") } }
            case .markNotViewed:
                Button { onViewed(false) } label: { Label { Text("Mark as Not Viewed", bundle: .module) } icon: { Image(systemName: "square") } }
            case .copyPath:
                Button { onCopyPath?() } label: { Label { Text("Copy Path", bundle: .module) } icon: { Image(systemName: "doc.on.doc") } }
            }
        }
    }
}

/// Compact only: the whole header is the touch target (its own buttons take their taps first) and has a long-press
/// menu. Elsewhere nothing: a Mac header's blank space must not swallow the click that focuses the cards.
private struct CompactHeader<Items: View>: ViewModifier {
    let enabled: Bool
    let onTap: () -> Void
    @ViewBuilder let items: () -> Items

    func body(content: Content) -> some View {
        if enabled {
            content.contentShape(Rectangle()).onTapGesture(perform: onTap).contextMenu { items() }
        } else {
            content
        }
    }
}

/// Viewed: a checkbox on the Mac; on iOS (no checkbox style, a switch is too big for a header) a square that ticks,
/// labelled only where there is room.
struct DiffViewedToggleStyle: ToggleStyle {
    let layout: DiffSurfaceLayout

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: Spacing.xs) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .foregroundStyle(configuration.isOn ? Color.accentColor : .secondary)
                    .imageScale(.large)
                if layout == .standard { configuration.label }
            }
            .frame(minWidth: layout.headerMinHeight, minHeight: layout.headerMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

extension View {
    /// The Viewed checkbox: `.checkbox` on the Mac, `DiffViewedToggleStyle` on iOS.
    @ViewBuilder func viewedToggleStyle(layout: DiffSurfaceLayout) -> some View {
        #if os(macOS)
        checkboxToggleStyle()
        #else
        toggleStyle(DiffViewedToggleStyle(layout: layout))
        #endif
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
                if file.additions > 0 { Text(verbatim: DiffMarks.count(file.additions, .added)).foregroundStyle(Color.diffAdded) }
                if file.deletions > 0 { Text(verbatim: DiffMarks.count(file.deletions, .removed)).foregroundStyle(Color.diffRemoved) }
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

    /// About the height the hunks will take: cards a spinner high would all fit on screen and load at once (#1653).
    private var placeholderHeight: CGFloat? {
        DiffPresentation.estimatedRows(summary).map { CGFloat($0) * DiffFileView.lineHeight }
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
                    .frame(minHeight: placeholderHeight, alignment: .top)
            }
        }
        .task(id: "\(summary.path)|\(summary.hash)") { await source.load(summary.path) }
    }
}
