import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Holds the session's shared `DiffSession` (`DiffSessionRegistry`) while the diff tab is on screen: every window
/// showing the session's diff uses the same session, and the last one to go stops it (the daemon then stops watching).
struct DiffTab: View {
    @Environment(AppModel.self) private var app
    let session: Session
    let scene: SceneModel
    @State private var diffSession: DiffSession?

    var body: some View {
        // A stable container: the lifecycle modifiers must sit on a view that exists while `session` is still nil.
        ZStack {
            Color.clear
            if let diffSession {
                DiffSurfaceView(
                    session: diffSession, wantsFocus: scene.hasFocus(.diff, in: session),
                    onFocusGained: { [scene, session] in scene.setFocus(.diff, in: session) }
                )
            }
        }
        .onAppear {
            guard diffSession == nil else { return }
            diffSession = app.diffSessions.acquire(session.id)
        }
        .onDisappear {
            guard diffSession != nil else { return }
            diffSession = nil
            app.diffSessions.release(session.id)
        }
    }
}
