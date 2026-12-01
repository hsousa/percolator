import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A preview tab's body (#476, ADR 0004): toolbar, then the file rendered by its kind, following its changes. What shows
/// is `FilePreviewPresentation`; the file is the shared `FilePreviewSession`.
public struct FilePreviewSurface: View {
    /// What the toolbar's buttons do; nil hides a button the host can't offer.
    public struct Actions {
        public var copyPath: () -> Void
        /// This Mac only: hand the file to its default app.
        public var openInDefaultApp: (() -> Void)?
        /// Remote only: write the file's bytes where the person picks.
        public var save: (() -> Void)?
        /// Workspace files: select it in the session's Files tab.
        public var revealInFiles: (() -> Void)?

        public init(
            copyPath: @escaping () -> Void, openInDefaultApp: (() -> Void)?, save: (() -> Void)?, revealInFiles: (() -> Void)?
        ) {
            self.copyPath = copyPath
            self.openInDefaultApp = openInDefaultApp
            self.save = save
            self.revealInFiles = revealInFiles
        }
    }

    let preview: FilePreviewSession
    let onThisMac: Bool
    let actions: Actions
    /// The rendered Markdown's links (#521): the same routing as a transcript's (`LinkClickRoute`); nil previewer: no
    /// cards, web links through the system; nil files: file links do nothing.
    let linkPreviewer: LinkPreviewer?
    let files: TranscriptFiles?
    /// The session's diff (#1158): a changed workspace file offers File | Changes; nil offers none.
    let diff: (any DiffSource)?
    /// Used when the caller passes no `mode`.
    @State private var ownMode = FilePreviewPresentation.Mode.file
    private let externalMode: Binding<FilePreviewPresentation.Mode>?
    @State private var showsSource = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        preview: FilePreviewSession, onThisMac: Bool, actions: Actions, linkPreviewer: LinkPreviewer? = nil, files: TranscriptFiles? = nil,
        diff: (any DiffSource)? = nil, mode: Binding<FilePreviewPresentation.Mode>? = nil
    ) {
        self.preview = preview
        self.onThisMac = onThisMac
        self.actions = actions
        self.linkPreviewer = linkPreviewer
        self.files = files
        self.diff = diff
        externalMode = mode
    }

    private var path: String { preview.key.path }

    private var mode: Binding<FilePreviewPresentation.Mode> { externalMode ?? $ownMode }

    public var body: some View {
        let kind = preview.content.map { FilePreviewPresentation.kind(path: path, content: $0) }
        let toolbar = FilePreviewPresentation.toolbar(path: path, kind: kind, onThisMac: onThisMac, unavailable: preview.failure != nil || preview.isDeleted)
        let changes = FilePreviewPresentation.changes(path: path, summary: diff?.summary)
        let shown = FilePreviewPresentation.shownMode(mode.wrappedValue, changes: changes)
        VStack(spacing: 0) {
            toolbarView(toolbar, offersChanges: changes != nil, shown: shown)
            if let notLive = FilePreviewPresentation.notLiveText(preview.phase) {
                Text(verbatim: notLive)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Spacing.m)
                    .padding(.bottom, Spacing.xs)
                    .accessibilityIdentifier("preview-not-live")
                    .transition(.opacity)
            }
            Divider()
            // The file's view stays in the tree under Changes, hidden: removing it would lose its scroll offset, PDF
            // page and image zoom on the way back.
            ZStack {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        if preview.isDeleted, preview.failure == nil {
                            deletedBanner.transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .opacity(shown == .file ? 1 : 0)
                    .allowsHitTesting(shown == .file)
                    .accessibilityHidden(shown != .file)
                if shown == .changes, let diff, let changes {
                    DiffFileChangesView(source: diff, file: changes)
                        .background(.background)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // A file that stops changing is back on File for good: changing again later doesn't jump to its diff.
        .onChange(of: changes != nil) { _, has in
            if !has { mode.wrappedValue = .file }
        }
        .background(.background)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: preview.isDeleted)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: changes != nil)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: FilePreviewPresentation.notLiveText(preview.phase))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("preview-surface")
    }

    @ViewBuilder
    private var content: some View {
        switch FilePreviewPresentation.body(path: path, content: preview.content, failure: preview.failure) {
        case .loading:
            DelayedProgressView().accessibilityIdentifier("preview-loading")
        case let .markdown(text, truncated):
            if showsSource {
                FileTextView(text: text, truncated: truncated, path: path, idPrefix: "preview-source")
            } else {
                MarkdownPreviewView(text: text, truncated: truncated, revision: preview.revision)
                    .linkPreviews(linkPreviewer, files: files, item: path)
                    .overlay { LinkHoverBubbleLayer(hover: linkPreviewer?.hover) }
            }
        case let .text(text, truncated):
            FileTextView(text: text, truncated: truncated, path: path, idPrefix: "preview")
        case .pdf(let data):
            PDFPreviewView(data: data, label: FilePreviewPresentation.name(path))
        case let .image(data, size):
            ImagePreviewView(name: FilePreviewPresentation.name(path), data: data, size: size)
        case .placeholder(let placeholder):
            ContentUnavailableView {
                Label { Text(placeholder.title, bundle: .module) } icon: { Image(systemName: placeholder.symbol) }
            } description: {
                if let description = placeholder.description { Text(verbatim: description) }
            } actions: {
                if placeholder.retry {
                    Button(String(localized: "Retry", bundle: .module)) { preview.reload() }.accessibilityIdentifier("preview-retry")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(placeholder.id)
        }
    }

    private var deletedBanner: some View {
        Label {
            Text("This file was deleted. Showing what it held last.", bundle: .module)
        } icon: {
            Image(systemName: "trash")
        }
        .font(.callout)
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.s)
        .background(.regularMaterial, in: Capsule())
        .padding(Spacing.m)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("preview-deleted-banner")
    }

    private func toolbarView(_ toolbar: FilePreviewPresentation.Toolbar, offersChanges: Bool, shown: FilePreviewPresentation.Mode) -> some View {
        HStack(spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: toolbar.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .accessibilityIdentifier("preview-name")
                if toolbar.path != toolbar.name {
                    Text(verbatim: toolbar.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("preview-path")
                }
            }
            Spacer(minLength: Spacing.m)
            if offersChanges {
                Picker(selection: Binding(get: { shown }, set: { new in
                    withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { mode.wrappedValue = new }
                })) {
                    Text("File", bundle: .module).tag(FilePreviewPresentation.Mode.file)
                    Text("Changes", bundle: .module).tag(FilePreviewPresentation.Mode.changes)
                } label: {
                    Text("Show", bundle: .module)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("preview-mode")
                .transition(.opacity)
            }
            if toolbar.sourceToggle, shown == .file {
                Toggle(isOn: $showsSource) {
                    Label { Text("Source", bundle: .module) } icon: { Image(systemName: "chevron.left.forwardslash.chevron.right") }
                }
                .toggleStyle(.button)
                .labelStyle(.iconOnly)
                .help(Text("Show Source", bundle: .module))
                .accessibilityLabel(Text("Show Source", bundle: .module))
                .accessibilityIdentifier("preview-source-toggle")
            }
            iconButton("Copy Path", symbol: "doc.on.doc", id: "preview-copy-path", action: actions.copyPath)
            if toolbar.revealInFiles, let reveal = actions.revealInFiles {
                iconButton("Reveal in Files Tab", symbol: "folder", id: "preview-reveal-files", action: reveal)
            }
            if toolbar.openInDefaultApp, let open = actions.openInDefaultApp {
                iconButton("Open in Default App", symbol: "arrow.up.forward.app", id: "preview-open-default", action: open)
            }
            if toolbar.save, let save = actions.save {
                iconButton("Save…", symbol: "square.and.arrow.down", id: "preview-save", action: save)
                    .disabled(preview.content == nil)
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("preview-toolbar")
    }

    private func iconButton(_ title: LocalizedStringKey, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label { Text(title, bundle: .module) } icon: { Image(systemName: symbol) }
        }
        .labelStyle(.iconOnly)
        .help(Text(title, bundle: .module))
        .accessibilityLabel(Text(title, bundle: .module))
        .accessibilityIdentifier(id)
    }
}

/// Rendered markdown in a scroll view that keeps its offset when the file changes (`keptOffset`).
private struct MarkdownPreviewView: View {
    let text: String
    let truncated: Bool
    let revision: Int
    @State private var position = ScrollPosition(edge: .top)
    @State private var geometry = Geometry(offset: 0, content: 0, viewport: 0)

    struct Geometry: Equatable {
        var offset: CGFloat
        var content: CGFloat
        var viewport: CGFloat
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.m) {
                MarkdownBlock(text: text, isStreaming: false)
                if truncated {
                    Text("Showing the first 1 MiB.", bundle: .module)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("preview-markdown-truncated")
                }
            }
            .padding(Spacing.xl)
            .contentColumn()
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: Geometry.self) { scroll in
            Geometry(offset: scroll.contentOffset.y, content: scroll.contentSize.height, viewport: scroll.containerSize.height)
        } action: { _, new in
            geometry = new
        }
        .onChange(of: revision) {
            // The old offset, clamped to the new content once it is laid out.
            let offset = geometry.offset
            Task { @MainActor in
                position.scrollTo(y: FilePreviewPresentation.keptOffset(offset, contentHeight: geometry.content, viewportHeight: geometry.viewport))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("preview-markdown")
    }
}
