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
        /// A held read-only file (#1175): present the Save a Copy sheet. nil: the host has none.
        public var saveCopy: (() -> Void)?
        /// A host that shares instead of saving (iOS, #479): hand the file's bytes to the share sheet. Given, Save… is
        /// never offered (`FilePreviewPresentation.toolbar(sharesFiles:)`).
        public var share: (() -> Void)?

        public init(
            copyPath: @escaping () -> Void, openInDefaultApp: (() -> Void)?, save: (() -> Void)?, revealInFiles: (() -> Void)?,
            saveCopy: (() -> Void)? = nil, share: (() -> Void)? = nil
        ) {
            self.saveCopy = saveCopy
            self.copyPath = copyPath
            self.openInDefaultApp = openInDefaultApp
            self.save = save
            self.revealInFiles = revealInFiles
            self.share = share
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
    /// The file's editor (#1170): while its buffer is held the text (or Markdown source) is edited in place; nil, or a
    /// buffer the daemon can't hold, keeps the read-only preview.
    let editor: EditorDocument?
    /// The editor took keyboard focus (the host records the tab's focus, #1171).
    let onEditorFocus: (@MainActor () -> Void)?
    /// The tab's language and Wrap Lines (#1172, the host keeps them per tab); nil offers neither (the path's language,
    /// no wrap).
    let textOptions: TextOptions?
    /// The tab holds the window's remembered focus as it appears (a session shown again): the editor takes the caret.
    let wantsFocus: Bool
    /// The controls go to the host's nav bar (iOS, #1264: published as `paneBar`); the pane keeps the name and path.
    let barInNavigation: Bool
    /// This view's own controls in the nav bar (another surface instance publishes another id).
    @State private var paneBarID = UUID()

    /// A text preview's language pop-up and wrap toggle, at the right end of its status strip (#1172).
    public struct TextOptions {
        public var language: Binding<PreviewLanguageChoice>
        public var wraps: Binding<Bool>

        public init(language: Binding<PreviewLanguageChoice>, wraps: Binding<Bool>) {
            self.language = language
            self.wraps = wraps
        }
    }
    /// Used when the caller passes no `mode`.
    @State private var ownMode = FilePreviewPresentation.Mode.file
    private let externalMode: Binding<FilePreviewPresentation.Mode>?
    /// Used when the caller passes no `source`.
    @State private var ownShowsSource = false
    private let externalSource: Binding<Bool>?
    /// +1 each time the person turns Source on: the editor takes the caret (#1222).
    @State private var editorFocusRequest = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `source`: Markdown's Source toggle, when the host keeps it (the tab's place, #1222). `wantsFocus`: the tab holds
    /// the window's focus as it appears.
    public init(
        preview: FilePreviewSession, onThisMac: Bool, actions: Actions, linkPreviewer: LinkPreviewer? = nil, files: TranscriptFiles? = nil,
        diff: (any DiffSource)? = nil, mode: Binding<FilePreviewPresentation.Mode>? = nil, editor: EditorDocument? = nil,
        onEditorFocus: (@MainActor () -> Void)? = nil, textOptions: TextOptions? = nil, source: Binding<Bool>? = nil,
        wantsFocus: Bool = false, barInNavigation: Bool = false
    ) {
        self.barInNavigation = barInNavigation
        externalSource = source
        self.wantsFocus = wantsFocus
        self.preview = preview
        self.onThisMac = onThisMac
        self.actions = actions
        self.linkPreviewer = linkPreviewer
        self.files = files
        self.diff = diff
        self.editor = editor
        self.onEditorFocus = onEditorFocus
        self.textOptions = textOptions
        externalMode = mode
    }

    private var path: String { preview.key.path }

    private var mode: Binding<FilePreviewPresentation.Mode> { externalMode ?? $ownMode }

    private var sourceBinding: Binding<Bool> { externalSource ?? $ownShowsSource }

    private var showsSource: Bool { sourceBinding.wrappedValue }

    /// The Source toggle: turning it on asks the editor for the caret.
    private var sourceToggle: Binding<Bool> {
        Binding(get: { sourceBinding.wrappedValue }, set: { on in
            if on, !sourceBinding.wrappedValue { editorFocusRequest += 1 }
            sourceBinding.wrappedValue = on
        })
    }

    /// The editor's state for the strip and notice rules.
    private var editorState: EditorPresentation.Editor? {
        editor.map { EditorPresentation.Editor($0.session, editedHere: $0.editedHere) }
    }

    /// The editor shows the file (its buffer is held).
    private var editing: Bool { editorState?.showsEditor == true }

    private var languageChoice: PreviewLanguageChoice { textOptions?.language.wrappedValue ?? .detected }

    private var wraps: Bool { textOptions?.wraps.wrappedValue ?? false }

    /// The body is lines of text (the editor, a read-only text, Markdown's source), not rendered Markdown.
    private var showsTextLines: Bool {
        switch shownBody {
        case .text: true
        case .markdown: showsSource
        default: false
        }
    }

    public var body: some View {
        let kind = editing ? FilePreviewPresentation.editedKind(path: path)
            : preview.content.map { FilePreviewPresentation.kind(path: path, content: $0) }
        let toolbar = FilePreviewPresentation.toolbar(
            path: path, kind: kind, onThisMac: onThisMac, unavailable: preview.failure != nil || preview.isDeleted,
            sharesFiles: actions.share != nil)
        let notice = EditorPresentation.notice(
            editor: editorState, deleted: preview.isDeleted && preview.failure == nil, size: preview.content?.size, showsText: shownText != nil,
            offersSaveCopy: actions.saveCopy != nil
        )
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
            if let notice {
                EditorNoticeBar(notice: notice, editAnyway: { editor?.session.unlock() }, saveCopy: { actions.saveCopy?() })
                    .transition(.opacity)
            }
            Divider()
            // The file's view stays in the tree under Changes, hidden: removing it would lose its scroll offset, PDF
            // page and image zoom on the way back.
            ZStack {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            if let text = shownText, shown == .file {
                Divider()
                statusStrip(text: text)
            }
        }
        .modifier(PreviewPaneBarChrome(
            enabled: barInNavigation, id: paneBarID, path: path,
            bar: FilePreviewPresentation.paneBar(toolbar, offersChanges: changes != nil, shown: shown),
            shown: shown, showsSource: showsSource, shareEnabled: preview.content != nil,
            mode: Binding(get: { shown }, set: { new in
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { mode.wrappedValue = new }
            }),
            source: sourceToggle, actions: actions))
        // The pop-up's language re-highlights the editor (a new document starts in it: the host passes it).
        .onChange(of: PreviewLanguageMenu.resolve(languageChoice, path: path)) { _, language in editor?.setLanguage(language) }
        // A file that stops changing is back on File for good: changing again later doesn't jump to its diff.
        .onChange(of: changes != nil) { _, has in
            if !has { mode.wrappedValue = .file }
        }
        // Back on screen with the window's focus (#1222): the editor asks for it once shown.
        .onAppear { if wantsFocus { editorFocusRequest += 1 } }
        .background(.background)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: notice)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: changes != nil)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: FilePreviewPresentation.notLiveText(preview.phase))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("preview-surface")
    }

    /// What the body shows: the editor's text while it holds the buffer, else the preview's. Only the rendered Markdown
    /// reads the editor's text (the editor view has its own): a keystroke must not run this body.
    private var shownBody: FilePreviewPresentation.Body {
        if editing, let editor {
            guard FilePreviewPresentation.editedKind(path: path) == .markdown else { return .text("", truncated: false) }
            return .markdown(showsSource ? "" : editor.session.text, truncated: false)
        }
        return FilePreviewPresentation.body(path: path, content: preview.content, failure: preview.failure)
    }

    /// The text of a text or Markdown body (the strip shows under those only).
    private var shownText: String? {
        switch shownBody {
        case .text(let text, _), .markdown(let text, _): text
        default: nil
        }
    }

    @ViewBuilder
    private func statusStrip(text: String) -> some View {
        if editing, let editor {
            EditorStatusStrip(strip: editor.strip) { accessories }
        } else {
            ReadOnlyStatusStrip(text: text, editor: editorState, bom: editor?.session.hasBOM ?? false) { accessories }
        }
    }

    @ViewBuilder
    private var accessories: some View {
        if let textOptions, showsTextLines {
            PreviewTextAccessories(menu: PreviewLanguageMenu(path: path, choice: languageChoice), wraps: textOptions.wraps) { picked in
                textOptions.language.wrappedValue = PreviewLanguageMenu.choice(picking: picked, path: path)
            }
        }
    }

    /// The text body: the editor while it holds the buffer (AppKit or UIKit twin), else the preview's lines.
    @ViewBuilder
    private func textBody(_ text: String, truncated: Bool, idPrefix: String) -> some View {
        if editing, let editor {
            EditorTextView(
                document: editor, isEditable: editor.session.canEdit, wraps: wraps, focusRequest: editorFocusRequest,
                onFocusGained: onEditorFocus
            )
        } else {
            readOnlyText(text, truncated: truncated, idPrefix: idPrefix)
        }
    }

    private func readOnlyText(_ text: String, truncated: Bool, idPrefix: String) -> some View {
        FileTextView(
            text: text, truncated: truncated, path: path, idPrefix: idPrefix, language: languageChoice,
            wraps: wraps
        )
    }

    @ViewBuilder
    private var content: some View {
        switch shownBody {
        case .loading:
            DelayedProgressView().accessibilityIdentifier("preview-loading")
        case let .markdown(text, truncated):
            if showsSource {
                textBody(text, truncated: truncated, idPrefix: "preview-source")
            } else {
                // Text from elsewhere keeps the offset: the editor's while it holds the buffer, else the preview's.
                MarkdownPreviewView(text: text, truncated: truncated, revision: editing ? editor?.foreignChanges ?? 0 : preview.revision)
                    .linkPreviews(linkPreviewer, files: files, item: path)
                    .overlay { LinkHoverBubbleLayer(hover: linkPreviewer?.hover) }
            }
        case let .text(text, truncated):
            textBody(text, truncated: truncated, idPrefix: "preview")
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
            .emptyStateFill()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(placeholder.id)
        }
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
            if !barInNavigation {
                controls(toolbar, offersChanges: offersChanges, shown: shown)
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("preview-toolbar")
    }

    /// The in-pane bar's controls (the Mac's; iOS puts them in the nav bar).
    @ViewBuilder
    private func controls(_ toolbar: FilePreviewPresentation.Toolbar, offersChanges: Bool, shown: FilePreviewPresentation.Mode) -> some View {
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
            Toggle(isOn: sourceToggle) {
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
        if toolbar.share, let share = actions.share {
            iconButton("Share", symbol: "square.and.arrow.up", id: "preview-share", action: share)
                .disabled(preview.content == nil)
        }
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

/// The strip of a read-only preview (no editor buffer): no caret, line ending from the shown text.
private struct ReadOnlyStatusStrip<Accessories: View>: View {
    let text: String
    let editor: EditorPresentation.Editor?
    /// The file's BOM when its buffer said (a refused or still-opening one), else none known.
    let bom: Bool
    @ViewBuilder let accessories: Accessories

    var body: some View {
        EditorStatusStrip(strip: EditorPresentation.strip(
            editor: editor, savePending: false, selection: nil, lines: EditorLineIndex(text), bom: bom
        )) { accessories }
    }
}

/// What the preview's nav-bar controls show (the `paneBar` key).
private struct PreviewPaneBarKey: Equatable {
    /// The file: Copy Path and Share act on it (a tab moved to another file keeps this surface).
    var path: String
    var bar: FilePreviewPresentation.PaneBar
    var shown: FilePreviewPresentation.Mode
    var showsSource: Bool
    var shareEnabled: Bool
}

/// Publishes the preview's controls for the host's nav bar (#1264): Source and Share, then ⋯ with File/Changes and Copy
/// Path. Ids as the in-pane bar's.
private struct PreviewPaneBarChrome: ViewModifier {
    let enabled: Bool
    let id: UUID
    let path: String
    let bar: FilePreviewPresentation.PaneBar
    let shown: FilePreviewPresentation.Mode
    let showsSource: Bool
    let shareEnabled: Bool
    let mode: Binding<FilePreviewPresentation.Mode>
    let source: Binding<Bool>
    let actions: FilePreviewSurface.Actions

    func body(content: Content) -> some View {
        if enabled {
            content.paneBar(id: id, key: PreviewPaneBarKey(path: path, bar: bar, shown: shown, showsSource: showsSource, shareEnabled: shareEnabled)) {
                PreviewPaneBar(bar: bar, shareEnabled: shareEnabled, mode: mode, source: source, actions: actions)
            }
        } else {
            content
        }
    }
}

private struct PreviewPaneBar: View {
    let bar: FilePreviewPresentation.PaneBar
    let shareEnabled: Bool
    let mode: Binding<FilePreviewPresentation.Mode>
    let source: Binding<Bool>
    let actions: FilePreviewSurface.Actions

    var body: some View {
        GlassEffectContainer(spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                if !bar.primary.isEmpty {
                    PaneBarGroup {
                        ForEach(bar.primary, id: \.self) { item in primary(item) }
                    }
                }
                PaneBarGroup { more }
            }
        }
    }

    @ViewBuilder private func primary(_ item: FilePreviewPresentation.PaneBar.Primary) -> some View {
        switch item {
        case .source:
            Button { source.wrappedValue.toggle() } label: {
                PaneBarIcon(systemImage: "chevron.left.forwardslash.chevron.right")
                    .background(Circle().fill(Color.accentColor.opacity(source.wrappedValue ? 0.2 : 0)).padding(Spacing.xs))
            }
                .buttonStyle(.plain)
                .accessibilityAddTraits(source.wrappedValue ? .isSelected : [])
                .help(Text("Show Source", bundle: .module))
                .accessibilityLabel(Text("Show Source", bundle: .module))
                .accessibilityIdentifier("preview-source-toggle")
        case .share:
            PaneBarButton(systemImage: "square.and.arrow.up", title: Text("Share", bundle: .module), id: "preview-share",
                          enabled: shareEnabled) { actions.share?() }
        }
    }

    private var more: some View {
        PaneBarMenu {
            ForEach(bar.more, id: \.self) { item in
                switch item {
                case .mode:
                    Picker(selection: mode) {
                        Text("File", bundle: .module).tag(FilePreviewPresentation.Mode.file)
                        Text("Changes", bundle: .module).tag(FilePreviewPresentation.Mode.changes)
                    } label: {
                        Text("Show", bundle: .module)
                    }
                    .pickerStyle(.inline)
                case .copyPath:
                    Button(action: actions.copyPath) {
                        Label { Text("Copy Path", bundle: .module) } icon: { Image(systemName: "doc.on.doc") }
                    }
                }
            }
        }
        .help(Text("More", bundle: .module))
        .accessibilityLabel(Text("More", bundle: .module))
        .accessibilityIdentifier("preview-more-menu")
    }
}
