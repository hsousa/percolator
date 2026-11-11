import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UniformTypeIdentifiers

/// A file preview tab (#476, ADR 0004): holds the file's shared `FilePreviewSession` (`HostScope.filePreviews`) while on
/// screen and draws `FilePreviewSurface`. A tab whose entry the session lacks (closing) draws nothing.
struct PreviewTab: View {
    let tabID: PreviewTabID
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @State private var lease: Lease?

    /// One file's lease: the tab's path may change only by closing and reopening (one tab per file), so a lease is keyed
    /// by the path it was taken for.
    private struct Lease {
        let key: FilePreviewKey
        let preview: FilePreviewSession
    }

    private var path: String? { session.previewTabs?.first { $0.id == tabID }?.path }

    var body: some View {
        ZStack {
            Color.clear
            if let lease {
                FilePreviewSurface(preview: lease.preview, onThisMac: host.ref == .local, actions: actions(for: lease.key.path))
            }
        }
        .onAppear { acquire() }
        .onChange(of: path) { release(); acquire() }
        // Unarchived while shown: the daemon ended (or refused) the watch while archived; follow again.
        .onChange(of: session.status) { old, new in Self.statusChanged(from: old, to: new, preview: lease?.preview) }
        .onDisappear { release() }
    }

    /// A session leaving `archived` follows its preview again (`restart`); any other change does nothing.
    static func statusChanged(from old: SessionStatus, to new: SessionStatus, preview: FilePreviewSession?) {
        guard old == .archived, new != .archived else { return }
        preview?.restart()
    }

    private func acquire() {
        guard lease == nil, let path else { return }
        let key = FilePreviewKey(session: session.id, path: path)
        lease = Lease(key: key, preview: host.filePreviews.acquire(key))
    }

    private func release() {
        guard let lease else { return }
        host.filePreviews.release(lease.key)
        self.lease = nil
    }

    private func actions(for path: String) -> FilePreviewSurface.Actions {
        PreviewActions(store: host.store, scene: scene, session: session.id, onThisMac: host.ref == .local)
            .surfaceActions(path: path) { [lease] in try await lease?.preview.fullBytes() ?? Data() }
    }
}

/// The preview toolbar's actions. Each reads the store's session and projects when used, never when the body ran. Only
/// This Mac's files are on this Mac: Open in Default App there, Save… (the fetched bytes) for a remote. `pasteboard`,
/// `open` and `choose` are tests' seams.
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

    func surfaceActions(path: String, bytes: @escaping @MainActor () async throws -> Data) -> FilePreviewSurface.Actions {
        FilePreviewSurface.Actions(
            copyPath: { pasteboard.setString(absolutePath(path) ?? path) },
            openInDefaultApp: onThisMac ? { openInDefaultApp(path) } : nil,
            save: onThisMac ? nil : {
                // The clicked window, taken at the click (#392: a free-standing panel can open unseen).
                let window = NSApp.currentEvent?.window ?? NSApp.keyWindow
                Task { await save(path, window: window, bytes: bytes) }
            },
            revealInFiles: FilePreviewPresentation.isWorkspacePath(path) ? { revealInFiles(path) } : nil
        )
    }

    /// The file's absolute path on its host (nil while a workspace file's project is unknown).
    func absolutePath(_ path: String) -> String? {
        let root = store.session(session).flatMap { FilesTab.workspaceRoot(of: $0, projects: store.projects) }
        return FilePreviewPresentation.absolutePath(stored: path, workspaceRoot: root)
    }

    /// A file its default app would run instead of show (a script Terminal executes, an app) is revealed in Finder instead.
    func openInDefaultApp(_ path: String) {
        guard onThisMac, let absolute = absolutePath(path) else { return }
        let url = URL(filePath: absolute)
        if Self.runsWhenOpened(url) { revealInFinder(url) } else { open(url) }
    }

    /// Opening it runs it: apps, installers, executables and Terminal's script/profile types (`.command`, `.tool`, `.terminal`).
    static func runsWhenOpened(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        let running: Set<String> = ["command", "tool", "terminal", "app", "workflow", "action", "pkg", "mpkg", "scpt", "applescript"]
        if running.contains(ext) { return true }
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .application) || type.conforms(to: .applicationBundle)
            || (type.conforms(to: .executable) && !type.conforms(to: .sourceCode))
    }

    /// The panel named after the file; the whole file is read (chunks past the 1 MiB text cut) and written where picked.
    /// A failed read or write shows in the window's alert.
    func save(_ path: String, window: NSWindow?, bytes: @MainActor () async throws -> Data) async {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = FilePreviewPresentation.name(path)
        panel.canCreateDirectories = true
        guard let url = await choose(panel, window) else { return }
        do {
            try await bytes().write(to: url, options: .atomic)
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
