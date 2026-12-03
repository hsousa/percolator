import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A file preview tab (#476, ADR 0004): holds the file's shared `FilePreviewSession` (`HostScope.filePreviews`) while on
/// screen and draws `FilePreviewSurface`. A tab whose entry the session lacks (closing) draws nothing. A workspace file
/// also holds the session's shared `DiffSession` (#1158): a changed one offers File | Changes. A text file also holds its
/// shared `EditorSession` (#1170, `HostScope.editorSessions`) with this tab's own `EditorDocument`: edited in place.
struct PreviewTab: View {
    let tabID: PreviewTabID
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @Environment(AppModel.self) private var app
    @State private var lease: Lease?
    @State private var diff: SessionLease<DiffSession>?
    /// File or Changes (#1158), per tab while it shows; a new file starts at File.
    @State private var mode = FilePreviewPresentation.Mode.file
    /// Open in Default App is offered (#522): asked again whenever the file changes.
    @State private var opensInDefaultApp = false
    /// The rendered Markdown's links (#521), one per tab like an agent surface's (identity-compared).
    @State private var linkPreviewer: LinkPreviewer?
    @State private var files: TranscriptFiles?
    /// Markdown's Source toggle, kept with the tab's place (#1222).
    @State private var showsSource = false

    /// One file's lease: the tab's path may change only by closing and reopening (one tab per file), so a lease is keyed
    /// by the path it was taken for.
    private struct Lease {
        let key: FilePreviewKey
        let preview: FilePreviewSession
        /// This tab's view of the file's editor buffer; nil for an image or PDF.
        let editor: EditorDocument?
    }

    private var path: String? { session.previewTabs?.first { $0.id == tabID }?.path }

    var body: some View {
        ZStack {
            Color.clear
            if let lease {
                FilePreviewSurface(
                    preview: lease.preview, onThisMac: host.ref == .local, actions: actions(for: lease.key.path),
                    linkPreviewer: linkPreviewer, files: files, diff: diff?.session, mode: $mode, editor: lease.editor,
                    onEditorFocus: { [scene, session, tabID] in scene.setFocus(.preview(tabID), in: session) },
                    textOptions: textOptions(path: lease.key.path), source: $showsSource,
                    wantsFocus: scene.hasFocus(.preview(tabID), in: session)
                )
            }
        }
        // The last answer stays until the next arrives (a file being written must not blink the button); a new file
        // starts at false (`release`).
        .task(id: openCheck) {
            guard let path = lease?.key.path else { return }
            let opens = await previewActions.opensInDefaultApp(path)
            if !Task.isCancelled { opensInDefaultApp = opens }
        }
        .onAppear {
            if linkPreviewer == nil { linkPreviewer = host.linkPreviewer(scene: scene, session: session.id) }
            if files == nil { files = host.transcriptFiles(scene: scene, session: session.id) }
            acquire()
        }
        .onChange(of: path) { release(); mode = .file; acquire() }
        // Unarchived while shown: the daemon ended (or refused) the watch while archived; follow again.
        .onChange(of: session.status) { old, new in Self.statusChanged(from: old, to: new, preview: lease?.preview) }
        .onDisappear { release() }
    }

    /// The tab's language and Wrap Lines (#1172), kept per tab on this Mac.
    private func textOptions(path: String) -> FilePreviewSurface.TextOptions {
        let options = app.previewTextOptions
        let tab = tabID.description
        return FilePreviewSurface.TextOptions(
            language: Binding(get: { options.language(tab: tab, path: path) }, set: { options.setLanguage($0, tab: tab, path: path) }),
            wraps: Binding(get: { options.wraps(tab: tab, path: path) }, set: { options.setWraps($0, tab: tab, path: path) })
        )
    }

    /// A session leaving `archived` follows its preview again (`restart`); any other change does nothing.
    static func statusChanged(from old: SessionStatus, to new: SessionStatus, preview: FilePreviewSession?) {
        guard old == .archived, new != .archived else { return }
        preview?.restart()
    }

    private func acquire() {
        guard lease == nil, let path else { return }
        let key = FilePreviewKey(session: session.id, path: path)
        app.previewTextOptions.touch(tab: tabID.description, path: path)
        let language = PreviewLanguageMenu.resolve(app.previewTextOptions.language(tab: tabID.description, path: path), path: path)
        let editor = FilePreviewPresentation.opensEditor(path: path)
            ? EditorDocument(session: host.editorSessions.acquire(key), language: language) : nil
        // Back where the tab was before it left the screen (another session shown, #1222).
        let kept = scene.editorPlaces.recall(tab: tabID.description, path: path)
        showsSource = kept.showsSource
        if let editor, let place = kept.place { editor.restore(place) }
        lease = Lease(key: key, preview: host.filePreviews.acquire(key), editor: editor)
        if let editor { scene.setEditor(editor, for: tabID) }
        if Self.followsDiff(path) { diff = SessionLease.acquire(DiffSessionKey(session.id), from: host.diffSessions) }
    }

    /// Only a workspace file can be in the session's diff.
    static func followsDiff(_ path: String) -> Bool { FilePreviewPresentation.isWorkspacePath(path) }

    private func release() {
        guard let lease else { return }
        scene.editorPlaces.store(
            EditorTabPlace(place: lease.editor?.place, showsSource: showsSource), tab: tabID.description, path: lease.key.path
        )
        host.filePreviews.release(lease.key)
        if let editor = lease.editor {
            scene.removeEditor(editor, for: tabID)
            editor.close()
            host.editorSessions.release(lease.key)
        }
        self.lease = nil
        opensInDefaultApp = false
        if let held = diff {
            diff = nil
            held.release()
        }
    }

    /// What the Open in Default App check is keyed by: where the file is (a workspace root may arrive late), its
    /// content's revision and whether it is gone.
    private struct OpenCheck: Equatable {
        let path: String?
        let revision: Int?
        let deleted: Bool?
    }

    private var openCheck: OpenCheck {
        OpenCheck(
            path: lease.flatMap { previewActions.absolutePath($0.key.path) }, revision: lease?.preview.revision,
            deleted: lease?.preview.isDeleted
        )
    }

    private var previewActions: PreviewActions {
        PreviewActions(host: host, scene: scene, session: session.id)
    }

    private func actions(for path: String) -> FilePreviewSurface.Actions {
        previewActions.surfaceActions(path: path, opensInDefaultApp: opensInDefaultApp, editor: lease?.editor?.session) { [lease] in
            try await lease?.preview.fullBytes() ?? Data()
        }
    }
}

/// The preview toolbar's actions. Each reads the store's session and projects when used, never when the body ran. Only
/// This Mac's files are on this Mac: Open in Default App there (plain documents only, `DefaultAppPolicy`), Save… (the
/// fetched bytes) for a remote. `pasteboard`, `open`, `revealInFinder` and `choose` are tests' seams.
@MainActor
struct PreviewActions {
    let store: DaemonStore
    let scene: SceneModel
    let session: SessionID
    let onThisMac: Bool
    var pasteboard: MessagePasteboard = .system
    var open: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    var revealInFinder: @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    var choose: @MainActor (NSSavePanel, NSWindow?) async -> URL? = SimulatorScreenshotActions.present
    /// What a saved file is marked with (#536), asked at each save: the host's `FileQuarantine.for`.
    var quarantine: @MainActor () -> FileQuarantine = { .none }

    /// `opensInDefaultApp`: the tab's last `opensInDefaultApp(_:)` answer for the file.
    /// `editor`: the file's editor buffer, for Save a Copy (#1175: shown while it is held read-only).
    func surfaceActions(
        path: String, opensInDefaultApp: Bool, editor: EditorSession? = nil, bytes: @escaping @MainActor () async throws -> Data
    ) -> FilePreviewSurface.Actions {
        FilePreviewSurface.Actions(
            copyPath: { pasteboard.setString(absolutePath(path) ?? path) },
            openInDefaultApp: onThisMac && opensInDefaultApp ? { Task { await openInDefaultApp(path) } } : nil,
            save: onThisMac ? nil : {
                // The clicked window, taken at the click (#392: a free-standing panel can open unseen).
                let window = NSApp.currentEvent?.window ?? NSApp.keyWindow
                Task { await save(path, window: window, bytes: bytes) }
            },
            revealInFiles: FilePreviewPresentation.isWorkspacePath(path) ? { revealInFiles(path) } : nil,
            saveCopy: editor.map { editor in { requestSaveCopy(path, editor: editor) } }
        )
    }

    /// Presents the window's Save a Copy sheet (#1175) for `editor`'s buffer: folders listed with `files.list` on the
    /// file's host, the copy written by `editor.saveCopy`.
    func requestSaveCopy(_ path: String, editor: EditorSession) {
        let (store, session) = (store, session)
        let model = SaveCopyModel(
            sourcePath: path,
            list: { folder in
                guard let client = await store.client else { throw ClientError.connectionClosed }
                return try await client.listFiles(session: session, path: folder)
            },
            save: { try await editor.saveCopy(to: $0, replace: $1) }
        )
        scene.saveCopy = SceneModel.SaveCopyRequest(session: session, model: model)
    }

    /// The file's absolute path on its host (nil while a workspace file's project is unknown).
    func absolutePath(_ path: String) -> String? {
        let root = store.session(session).flatMap { FilesTab.workspaceRoot(of: $0, projects: store.projects) }
        return FilePreviewPresentation.absolutePath(stored: path, workspaceRoot: root)
    }

    /// Whether the toolbar offers Open in Default App: a This Mac file `DefaultAppPolicy` finds a plain document.
    func opensInDefaultApp(_ path: String) async -> Bool {
        guard onThisMac, let absolute = absolutePath(path) else { return false }
        return await DefaultAppPolicy.check(URL(filePath: absolute)) != nil
    }

    /// Checked again at the click (the file may have changed since the toolbar asked): opens the resolved document, so a
    /// link retargeted after the check can't redirect it; anything else is revealed in Finder instead.
    func openInDefaultApp(_ path: String) async {
        guard onThisMac, let absolute = absolutePath(path) else { return }
        let url = URL(filePath: absolute)
        if let target = await DefaultAppPolicy.check(url) { open(target) } else { revealInFinder(url) }
    }

    /// The panel named after the file; the whole file is read (chunks past the 1 MiB text cut) and written where picked.
    /// The written file is quarantined (#536); a failed read, write or mark (the file is then removed) shows in the
    /// window's alert.
    func save(_ path: String, window: NSWindow?, bytes: @MainActor () async throws -> Data) async {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = FilePreviewPresentation.name(path)
        panel.canCreateDirectories = true
        guard let url = await choose(panel, window) else { return }
        do {
            try await bytes().write(to: url, options: .atomic)
            try quarantine().apply(to: url)
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
        }
    }

    /// Selects the file in this window's Files tab (opening it), its folders expanded.
    func revealInFiles(_ path: String) {
        guard let current = store.session(session) else { return }
        Task { await WorkspaceActions(store: store, scene: scene).revealInFiles(path, in: current) }
    }
}

extension PreviewActions {
    /// `host`'s actions: Save… quarantines a remote host's files (#536).
    init(host: HostScope, scene: SceneModel, session: SessionID) {
        self.init(store: host.store, scene: scene, session: session, onThisMac: host.ref == .local)
        quarantine = { [connection = host.connection] in FileQuarantine.for(connection) }
    }
}
