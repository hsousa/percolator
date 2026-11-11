import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Holds the session's shared `FilesSession` (`FilesSessionRegistry`) and `DiffSession` (for the M/A/D marks) while the
/// Files tab is on screen, plus this window's `FileTreeModel` (expansion and selection kept in `ClientSceneState.files`).
struct FilesTab: View {
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @State private var files: SessionLease<FilesSession>?
    @State private var diff: SessionLease<DiffSession>?
    @State private var model: FileTreeModel?

    var body: some View {
        // A stable container: the lifecycle modifiers must sit on a view that exists while the leases are still nil.
        ZStack {
            Color.clear
            if let model {
                FilesSurfaceView(model: model, actions: actions)
                    .background {
                        if let diffSession = diff?.session { DiffMarksFeed(diff: diffSession, model: model) }
                    }
            }
        }
        .onAppear {
            guard files == nil else { return }
            let lease = SessionLease.acquire(session.id, from: host.filesSessions)
            files = lease
            diff = SessionLease.acquire(session.id, from: host.diffSessions)
            let made = Self.makeModel(files: lease.session, scene: scene, session: session.id)
            model = made
            // A Reveal in Files Tab that opened this tab is in the restored state already (`WorkspaceActions.revealInFiles`).
            scene.filesReveals[session.id] = nil
            // Immediate: `start` attaches before this returns, so an `onDisappear` right after always detaches it.
            Task.immediate { await made.start() }
        }
        // A Reveal in Files Tab while this tab is open (#476).
        .onChange(of: scene.filesReveals[session.id]) { _, path in
            guard let path, let model else { return }
            scene.filesReveals[session.id] = nil
            model.chooseResult(path)
        }
        // Unarchived while open: the follow the daemon refused (archived) is tried again.
        .onChange(of: session.status) { _, status in Self.statusChanged(to: status, files: files?.session) }
        .onDisappear {
            model?.stop()
            model = nil
            files?.release()
            files = nil
            diff?.release()
            diff = nil
        }
    }

    /// This window's tree over the shared session, restored from and saved to the window's `ClientSceneState.files`.
    static func makeModel(files: FilesSession, scene: SceneModel, session: SessionID) -> FileTreeModel {
        FileTreeModel(
            files: files, state: scene.state.filesState(for: session),
            onStateChange: { [scene] state in scene.state.setFilesState(state, for: session) }
        )
    }

    /// A session no longer archived revives a follow the daemon refused while it was (`retryIfUnavailable`: a no-op
    /// unless `.unavailable`). Diff isn't revived here (#226 keeps Diff's behaviour).
    static func statusChanged(to status: SessionStatus, files: FilesSession?) {
        guard status != .archived else { return }
        files?.retryIfUnavailable()
    }

    private var actions: FilesSurfaceView.Actions {
        Self.actions(store: host.store, scene: scene, session: session.id, onThisMac: host.ref == .local)
    }

    /// The surface's actions. Each reads the store's session and projects when used, never when the body ran, so a
    /// session or project change doesn't hand the surface new actions. Only This Mac's files are on this Mac: a remote's
    /// tab offers no Reveal in Finder. `pasteboard` and `revealInFinder` are tests' seams.
    static func actions(
        store: DaemonStore, scene: SceneModel, session id: SessionID, onThisMac: Bool, pasteboard: MessagePasteboard = .system,
        revealInFinder: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    ) -> FilesSurfaceView.Actions {
        FilesSurfaceView.Actions(
            openInDiff: { path in
                guard let current = store.session(id) else { return }
                Task { await WorkspaceActions(store: store, scene: scene).openDiff(in: current, selecting: path) }
            },
            copyPath: { path in pasteboard.setString(path) },
            reveal: onThisMac ? { path in
                guard let current = store.session(id), let root = workspaceRoot(of: current, projects: store.projects) else { return }
                revealInFinder(revealURL(root: root, path: path))
            } : nil
        )
    }

    /// The session's folder on its host (the daemon's rule: the project's path for a root session, else the worktree's);
    /// nil while the project is unknown.
    static func workspaceRoot(of session: Session, projects: [Project]) -> String? {
        switch session.workspace {
        case .root: projects.first { $0.id == session.projectID }?.path
        case .worktree(let path, _, _, _): path
        }
    }

    /// The absolute file URL of a workspace-relative path (`""` is the workspace itself).
    static func revealURL(root: String, path: String) -> URL {
        let base = URL(filePath: root, directoryHint: .isDirectory)
        return path.isEmpty ? base : base.appending(path: path)
    }
}

/// Feeds the session's diff into the tree's marks. Its own view, so a diff change re-evaluates only this (never the
/// Files surface's body).
private struct DiffMarksFeed: View {
    let diff: DiffSession
    let model: FileTreeModel

    var body: some View {
        Color.clear
            .onChange(of: diff.phase, initial: true) { model.apply(diff: diff) }
            .onChange(of: diff.summary) { model.apply(diff: diff) }
    }
}
