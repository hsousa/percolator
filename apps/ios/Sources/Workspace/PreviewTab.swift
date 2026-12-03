import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UIKit

/// A file preview tab (#1173; the rest of #479 later): holds the file's shared `FilePreviewSession` while on screen and
/// draws the shared `FilePreviewSurface`. A text file also holds its `EditorSession` with this tab's own `EditorDocument`:
/// edited in place, as on the Mac. A workspace file holds the session's `DiffSession` (File | Changes). Keyed
/// `.id` per scope + tab by the workspace; a tab the session no longer lists says it closed.
struct PreviewTab: View {
    let tabID: PreviewTabID
    let session: Session
    let scope: HostScope
    let memory: SceneViewMemory
    let textOptions: PreviewTextOptions
    /// The editor took the caret: the workspace records the tab's focus.
    let onFocus: @MainActor () -> Void
    @State private var lease: Lease?
    @State private var diff: SessionLease<DiffSession>?
    @State private var mode = FilePreviewPresentation.Mode.file
    @State private var showsSource = false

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
                    preview: lease.preview, onThisMac: false, actions: actions(path: lease.key.path), diff: diff?.session, mode: $mode,
                    editor: lease.editor, onEditorFocus: { [memory, tabID, session] in
                        if let editor = lease.editor { memory.activate(Self.active(editor, tab: tabID, session: session.id, path: lease.key.path)) }
                        onFocus()
                    },
                    textOptions: options(path: lease.key.path), source: $showsSource
                )
            } else if path == nil {
                ContentUnavailableView("Preview tab closed", systemImage: "doc")
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("preview-tab-closed")
            }
        }
        .onAppear { acquire() }
        .onChange(of: path) { release(); mode = .file; acquire() }
        // Unarchived while shown: the daemon ended the watch while archived; follow again.
        .onChange(of: session.status) { old, new in
            if old == .archived, new != .archived { lease?.preview.restart() }
        }
        .onDisappear { release() }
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
        if FilePreviewPresentation.isWorkspacePath(path) { diff = SessionLease.acquire(DiffSessionKey(session.id), from: scope.diffSessions) }
    }

    private func release() {
        guard let lease else { return }
        memory.editorPlaces.store(EditorTabPlace(place: lease.editor?.place, showsSource: showsSource), tab: tabID.description, path: lease.key.path)
        scope.filePreviews.release(lease.key)
        if let editor = lease.editor {
            memory.deactivate(editor)
            editor.close()
            scope.editorSessions.release(lease.key)
        }
        self.lease = nil
        if let held = diff {
            diff = nil
            held.release()
        }
    }

    /// Copy Path only for now: Share, Reveal in Files and Save… come with #479/#442.
    private func actions(path: String) -> FilePreviewSurface.Actions {
        FilePreviewSurface.Actions(
            copyPath: { [store = scope.store, session] in
                let root = store.session(session.id).flatMap { AgentSurfaceInputs.workspaceRoot(of: $0, projects: store.projects) }
                UIPasteboard.general.string = FilePreviewPresentation.absolutePath(stored: path, workspaceRoot: root) ?? path
            },
            openInDefaultApp: nil, save: nil, revealInFiles: nil
        )
    }
}
