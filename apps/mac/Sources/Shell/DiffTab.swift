import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Holds the session's shared `DiffSession` (`DiffSessionRegistry`) while the diff tab is on screen: every window
/// showing the session's diff uses the same session, and the last one to go stops it (the daemon then stops watching).
struct DiffTab: View {
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @State private var lease: SessionLease<DiffSession>?

    var body: some View {
        // A stable container: the lifecycle modifiers must sit on a view that exists while `session` is still nil.
        ZStack {
            Color.clear
            if let diffSession = lease?.session {
                DiffSurfaceView(
                    session: diffSession,
                    // The window's selection, so Files' Open in Diff can preselect a file (`SceneModel.diffSelections`).
                    selection: Binding(
                        get: { [scene, id = session.id] in scene.diffSelections[id] },
                        set: { [scene, id = session.id] in scene.diffSelections[id] = $0 }
                    ),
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
}
