import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Holds the session's shared `DiffSession` (`DiffSessionRegistry`) while the diff tab is on screen: every window
/// showing the session's diff uses the same session, and the last one to go stops it (the daemon then stops watching).
/// The window's review of the session (`SceneModel.diffReviews`) survives tab and session switches.
struct DiffTab: View {
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @State private var lease: SessionLease<DiffSession>?

    var body: some View {
        // Read here so a change made outside the surface (Open in Diff while the tab shows) re-renders it: the
        // surface's binding alone sees only its own writes.
        _ = scene.diffReviews[session.id]
        // A stable container: the lifecycle modifiers must sit on a view that exists while `session` is still nil.
        return ZStack {
            Color.clear
            if let diffSession = lease?.session {
                DiffSurfaceView(
                    source: diffSession,
                    state: Binding(
                        get: { [scene, id = session.id] in scene.diffReviews[id] ?? DiffReviewState() },
                        set: { [scene, id = session.id] in scene.diffReviews[id] = $0 }
                    ),
                    actions: Self.actions(store: host.store, scene: scene, session: session.id),
                    wantsFocus: scene.hasFocus(.diff, in: session),
                    onFocusGained: { [scene, session] in scene.setFocus(.diff, in: session) }
                )
            }
        }
        .onAppear {
            guard lease == nil else { return }
            lease = SessionLease.acquire(session.id, from: host.diffSessions)
        }
        .onDisappear {
            guard let held = lease else { return }
            lease = nil
            held.release()
        }
    }

    /// The surface's actions: Open shows the changed file (workspace-relative, as `preview.open` takes it) in a Preview
    /// tab, for the session as the store has it when clicked.
    static func actions(store: DaemonStore, scene: SceneModel, session id: SessionID) -> DiffSurfaceView.Actions {
        DiffSurfaceView.Actions(openFile: { [weak scene] path in
            guard let scene, let current = store.session(id) else { return }
            Task { await WorkspaceActions(store: store, scene: scene).openPreview(path: path, in: current) }
        })
    }
}
