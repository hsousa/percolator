import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Holds the session's shared `DiffSession` (`DiffSessionRegistry`) while the diff tab is on screen: every window
/// showing the session's diff uses the same session, and the last one to go stops it (the daemon then stops watching).
struct DiffTab: View {
    @Environment(AppModel.self) private var app
    let sessionID: SessionID
    @State private var session: DiffSession?

    var body: some View {
        // A stable container: the lifecycle modifiers must sit on a view that exists while `session` is still nil.
        ZStack {
            Color.clear
            if let session { DiffSurfaceView(session: session) }
        }
        .onAppear {
            guard session == nil else { return }
            session = app.diffSessions.acquire(sessionID)
        }
        .onDisappear {
            guard session != nil else { return }
            session = nil
            app.diffSessions.release(sessionID)
        }
    }
}
