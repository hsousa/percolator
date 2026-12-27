import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Holds the session's shared `DiffSession` (`DiffSessionRegistry`) while the diff tab is on screen: every window
/// showing the session's diff uses the same session, and the last one to go stops it (the daemon then stops watching).
/// The window's review of the session (`SceneModel.diffReviews`, its scope included) survives tab and session switches.
/// The Session scope's lease is held throughout (its summaries carry the commits the scope menu lists, #1154); another
/// scope's source (`Uncommitted`, one commit) is leased while it is the one shown.
struct DiffTab: View {
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @State private var lease: SessionLease<DiffSession>?
    @State private var scoped: ScopedLease?

    /// The source of a scope other than Session, and the choice it was leased for.
    private struct ScopedLease {
        let choice: DiffScopeChoice
        let source: any DiffSource
        let release: @MainActor () -> Void
    }

    var body: some View {
        // Read here so a change made outside the surface (Open in Diff while the tab shows) re-renders it: the
        // surface's binding alone sees only its own writes.
        let fresh = DiffReviewState(offersSession: host.store.workspaceProject(of: session.id) == nil)
        let choice = (scene.diffReviews[session.id] ?? fresh).scope
        // A stable container: the lifecycle modifiers must sit on a view that exists while `session` is still nil.
        return ZStack {
            Color.clear
            if let whole = lease?.session, let source = source(for: choice, whole: whole) {
                DiffSurfaceView(
                    source: source,
                    scopes: whole.summary.map { DiffSurfaceView.Scopes(commits: $0.commits ?? [], truncated: $0.commitsTruncated == true) },
                    state: Binding(
                        get: { [scene, id = session.id] in scene.diffReviews[id] ?? fresh },
                        set: { review in
                            // A scope picked in the menu: its source is leased before the write re-renders the tab, so
                            // no pass draws the new scope without one.
                            leaseSource(for: review.scope)
                            scene.diffReviews[session.id] = review
                        }
                    ),
                    actions: Self.actions(store: host.store, scene: scene, session: session.id),
                    wantsFocus: scene.hasFocus(.diff, in: session),
                    onFocusGained: { [scene, session] in scene.setFocus(.diff, in: session) }
                )
                .environment(\.surfaceFocusRequest, scene.surfaceFocusRequests[.diff, default: 0])
                // A new source is a new diff: its cards start over (scroll position, card on screen).
                .id(choice)
            }
        }
        .onAppear {
            guard lease == nil else { return }
            lease = SessionLease.acquire(DiffSessionKey(session.id), from: host.diffSessions)
            leaseSource(for: choice)
        }
        // A scope changed outside the surface (Open in Diff).
        .onChange(of: choice) { _, current in leaseSource(for: current) }
        .onDisappear {
            scoped?.release()
            scoped = nil
            guard let held = lease else { return }
            lease = nil
            held.release()
        }
    }

    private func source(for choice: DiffScopeChoice, whole: DiffSession) -> (any DiffSource)? {
        choice == .session ? whole : scoped.flatMap { $0.choice == choice ? $0.source : nil }
    }

    /// Leases `choice`'s source (none for Session: the tab's own lease) and lets go of the one it replaces.
    private func leaseSource(for choice: DiffScopeChoice) {
        guard scoped?.choice != choice else { return }
        scoped?.release()
        scoped = nil
        switch choice {
        case .session:
            break
        case .uncommitted:
            let held = SessionLease.acquire(DiffSessionKey(session.id, scope: .uncommitted), from: host.diffSessions)
            scoped = ScopedLease(choice: choice, source: held.session, release: { held.release() })
        case .commit(let sha):
            let held = SessionLease.acquire(CommitDiffKey(session.id, sha: sha), from: host.commitDiffs)
            scoped = ScopedLease(choice: choice, source: held.session, release: { held.release() })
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
