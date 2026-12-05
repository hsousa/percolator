import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UIKit

/// A file preview tab (#1173, #479): holds the file's shared `FilePreviewSession` while on screen and
/// draws the shared `FilePreviewSurface`. A text file also holds its `EditorSession` with this tab's own `EditorDocument`:
/// edited in place, as on the Mac. A workspace file holds the session's `DiffSession` (File | Changes). Keyed
/// `.id` per scope + tab by the workspace; a tab the session no longer lists says it closed. Share (#479) hands the file's
/// bytes to the share sheet (no Save… or Open in Default App on iOS); rendered Markdown's file links open preview tabs.
struct PreviewTab: View {
    let tabID: PreviewTabID
    let session: Session
    let scope: HostScope
    let memory: SceneViewMemory
    let textOptions: PreviewTextOptions
    /// Opens a file's preview tab (the rendered Markdown's file links).
    let openPreview: @MainActor (String) -> Void
    /// The editor took the caret: the workspace records the tab's focus.
    let onFocus: @MainActor () -> Void
    @State private var lease: Lease?
    @State private var diff: SessionLease<DiffSession>?
    @State private var mode = FilePreviewPresentation.Mode.file
    @State private var showsSource = false
    /// Unobserved: the rendered Markdown's file links.
    @State private var transcriptFiles = TranscriptFilesHolder()
    /// The file Share wrote, while its sheet is up; its folder goes with the tab.
    @State private var sharing: SharedFile?
    @State private var export = SharedFileExport()
    @State private var shareError: String?
    /// The export under way; another tap waits for it, leaving the tab cancels it.
    @State private var shareTask: Task<Void, Never>?

    private struct Lease {
        let key: FilePreviewKey
        let preview: FilePreviewSession
        let editor: EditorDocument?
    }

    private var path: String? { session.previewTabs?.first { $0.id == tabID }?.path }

    var body: some View {
        ZStack {
            Color.clear
            if let lease {
                // No `wantsFocus`: the caret on appear would bring the keyboard up over half the file; a tap or Source
                // takes it. The editor is Go to Line's once it has the caret (`SceneViewMemory.activate`).
                FilePreviewSurface(
                    preview: lease.preview, onThisMac: false, actions: actions(path: lease.key.path, preview: lease.preview, editor: lease.editor),
                    files: files, diff: diff?.session, mode: $mode,
                    editor: lease.editor, onEditorFocus: { [memory, tabID, session] in
                        if let editor = lease.editor { memory.activate(Self.active(editor, tab: tabID, session: session.id, path: lease.key.path)) }
                        onFocus()
                    },
                    textOptions: options(path: lease.key.path), source: $showsSource,
                    // Its controls in the nav bar (#1264).
                    barInNavigation: true
                )
            } else if path == nil {
                ContentUnavailableView("Preview tab closed", systemImage: "doc")
                    .emptyStateFill()
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("preview-tab-closed")
            }
        }
        // In a window, never `onAppear`/`onDisappear` (#1280: the stray disappear left the tab blank on screen).
        .whileInWindow { [export] attached in
            if attached {
                acquire()
            } else {
                shareTask?.cancel()
                release()
                export.removeAll()
            }
        }
        .onChange(of: path) { release(); mode = .file; acquire() }
        // Unarchived while shown: the daemon ended the watch while archived; follow again.
        .onChange(of: session.status) { old, new in
            if old == .archived, new != .archived { lease?.preview.restart() }
        }
        .sheet(item: $sharing) { file in
            ActivityShareSheet(file: file).presentationDetents([.medium, .large])
        }
        .alert("Couldn’t Share", isPresented: Binding(get: { shareError != nil }, set: { if !$0 { shareError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(shareError ?? "")
        }
    }

    private var files: TranscriptFiles {
        transcriptFiles.open = openPreview
        return transcriptFiles.files(for: session.id, scope: scope)
    }

    private static func active(_ editor: EditorDocument, tab: PreviewTabID, session: SessionID, path: String) -> SceneViewMemory.ActiveEditor {
        SceneViewMemory.ActiveEditor(tab: tab, session: session, document: editor, name: FilePreviewPresentation.name(path))
    }

    /// The tab's language and Wrap Lines (#1172), kept per tab on this device.
    private func options(path: String) -> FilePreviewSurface.TextOptions {
        let tab = tabID.description
        return FilePreviewSurface.TextOptions(
            language: Binding(get: { textOptions.language(tab: tab, path: path) }, set: { textOptions.setLanguage($0, tab: tab, path: path) }),
            wraps: Binding(get: { textOptions.wraps(tab: tab, path: path) }, set: { textOptions.setWraps($0, tab: tab, path: path) })
        )
    }

    private func acquire() {
        guard lease == nil, let path else { return }
        let key = FilePreviewKey(session: session.id, path: path)
        let tab = tabID.description
        textOptions.touch(tab: tab, path: path)
        let language = PreviewLanguageMenu.resolve(textOptions.language(tab: tab, path: path), path: path)
        let editor = FilePreviewPresentation.opensEditor(path: path)
            ? EditorDocument(session: scope.editorSessions.acquire(key), language: language) : nil
        // Back where the tab was before it left the screen (#1222).
        let kept = memory.editorPlaces.recall(tab: tab, path: path)
        showsSource = kept.showsSource
        if let editor, let place = kept.place { editor.restore(place) }
        lease = Lease(key: key, preview: scope.filePreviews.acquire(key), editor: editor)
        // An agent's range (#1227) parked for this tab goes to it (after the restored place: the range wins).
        if let editor { memory.setEditor(editor, for: tabID) }
        if FilePreviewPresentation.isWorkspacePath(path) { diff = SessionLease.acquire(DiffSessionKey(session.id), from: scope.diffSessions) }
    }

    private func release() {
        guard let lease else { return }
        memory.editorPlaces.store(EditorTabPlace(place: lease.editor?.place, showsSource: showsSource), tab: tabID.description, path: lease.key.path)
        scope.filePreviews.release(lease.key)
        if let editor = lease.editor {
            memory.deactivate(editor)
            memory.removeEditor(editor, for: tabID)
            editor.close()
            scope.editorSessions.release(lease.key)
        }
        self.lease = nil
        if let held = diff {
            diff = nil
            held.release()
        }
    }

    /// Copy Path and Share (#479); Reveal in Files comes with #442.
    private func actions(path: String, preview: FilePreviewSession, editor: EditorDocument?) -> FilePreviewSurface.Actions {
        FilePreviewSurface.Actions(
            copyPath: { [store = scope.store, session] in
                let root = store.session(session.id).flatMap { AgentSurfaceInputs.workspaceRoot(of: $0, projects: store.projects) }
                UIPasteboard.general.string = FilePreviewPresentation.absolutePath(stored: path, workspaceRoot: root) ?? path
            },
            openInDefaultApp: nil, save: nil, revealInFiles: nil,
            share: { share(path: path, preview: preview, editor: editor) }
        )
    }

    /// The file as shown when edited here (`EditorDocument.sharedBytes`), else read whole from its host (a text preview
    /// may hold only its first part), written under its name, then the sheet. One at a time; a tab left meanwhile drops it.
    private func share(path: String, preview: FilePreviewSession, editor: EditorDocument?) {
        guard shareTask == nil else { return }
        let edited = editor?.sharedBytes
        shareTask = Task {
            defer { shareTask = nil }
            do {
                let data: Data
                if let edited { data = edited } else { data = try await preview.fullBytes() }
                try Task.checkCancellation()
                let url = try await Task.detached { [export] in try export.write(data, name: path) }.value
                guard !Task.isCancelled else {
                    export.remove(url)
                    return
                }
                sharing = SharedFile(url: url)
            } catch is CancellationError {
                return
            } catch {
                shareError = ErrorMessage.text(for: error)
            }
        }
    }
}
