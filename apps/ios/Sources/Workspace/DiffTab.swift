import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UIKit

/// The Diff tab (#441): the shared `DiffSurfaceView` over the session's shared `DiffSession` (the Mac's `DiffTab`, same
/// leases). The Session scope's lease is held while shown (its summaries list the commits the scope menu offers); another
/// scope's source (Uncommitted, one commit) is leased while it is the one shown. The review (scope, Viewed, collapse,
/// Wrap Lines) is this window's, per session (`WorkspaceViewState.diffReview`), so it survives tab and session switches.
/// Compact width = the iPhone layout (navigator sheet, ⋯ menu, Wrap Lines on by default); regular = the Mac's.
/// Keyed `.id` per scope + session by the workspace.
struct DiffTab: View {
    let session: Session
    let scope: HostScope
    let state: WorkspaceViewState
    let isCompact: Bool
    /// Opens a changed file (session-relative) in a Preview tab.
    let openFile: @MainActor (String) -> Void
    @State private var lease: SessionLease<DiffSession>?
    @State private var scoped: ScopedLease?

    private struct ScopedLease {
        let choice: DiffScopeChoice
        let source: any DiffSource
        let release: @MainActor () -> Void
    }

    private var layout: DiffSurfaceLayout { isCompact ? .compact : .standard }

    var body: some View {
        // Read here so a write made outside the surface re-renders it (a custom binding alone sees only its own writes).
        let fresh = DiffReviewState(layout: layout, offersSession: scope.store.workspaceProject(of: session.id) == nil)
        let review = state.diffReview ?? fresh
        let choice = review.scope
        ZStack {
            Color.clear
            if let whole = lease?.session, let source = source(for: choice, whole: whole) {
                DiffSurfaceView(
                    source: source,
                    scopes: whole.summary.map { DiffSurfaceView.Scopes(commits: $0.commits ?? [], truncated: $0.commitsTruncated == true) },
                    state: Binding(
                        get: { [state] in state.diffReview ?? fresh },
                        set: { review in
                            // A scope picked in the menu is leased before the write re-renders the tab.
                            leaseSource(for: review.scope)
                            state.diffReview = review
                        }
                    ),
                    actions: actions,
                    layout: layout,
                    // ≡ and ⋯ in the nav bar (#1264).
                    barInNavigation: true
                )
                // A new source is a new diff: its cards start over.
                .id(choice)
            }
        }
        .onAppear {
            // The window's first look at this session's diff decides its Wrap Lines default.
            if state.diffReview == nil { state.diffReview = fresh }
        }
        .onChange(of: choice) { _, current in leaseSource(for: current) }
        // In a window, never `onAppear`/`onDisappear` (#1280: the stray disappear left the tab blank on screen).
        .whileInWindow { attached in
            if attached {
                guard lease == nil else { return }
                lease = SessionLease.acquire(DiffSessionKey(session.id), from: scope.diffSessions)
                leaseSource(for: choice)
            } else {
                scoped?.release()
                scoped = nil
                guard let held = lease else { return }
                lease = nil
                held.release()
            }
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
            let held = SessionLease.acquire(DiffSessionKey(session.id, scope: .uncommitted), from: scope.diffSessions)
            scoped = ScopedLease(choice: choice, source: held.session, release: { held.release() })
        case .commit(let sha):
            let held = SessionLease.acquire(CommitDiffKey(session.id, sha: sha), from: scope.commitDiffs)
            scoped = ScopedLease(choice: choice, source: held.session, release: { held.release() })
        }
    }

    /// Open shows the file in a Preview tab; Copy Path copies its absolute path on the host (as the Preview tab's).
    private var actions: DiffSurfaceView.Actions {
        DiffSurfaceView.Actions(
            openFile: { path in openFile(path) },
            copyPath: { [store = scope.store, id = session.id] path in
                let root = store.session(id).flatMap { AgentSurfaceInputs.workspaceRoot(of: $0, projects: store.projects) }
                UIPasteboard.general.string = FilePreviewPresentation.absolutePath(stored: path, workspaceRoot: root) ?? path
            }
        )
    }
}
