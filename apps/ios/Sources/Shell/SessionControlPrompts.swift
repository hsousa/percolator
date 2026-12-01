import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The questions Archive and Remove Project ask in one scene (#439), set by the row and header menus and the palette
/// (`IOSPaletteActions`), presented by `ShellView` (`sessionControlDialogs`). What to ask and send: PercolatorUI
/// `SessionControls`/`RemoveProjectFlow`, the Mac's rules.
@MainActor @Observable final class SessionControlPrompts {
    /// An Archive the daemon refused (`workRunning`, or uncommitted changes in `refusal`).
    struct Archive: Identifiable {
        let session: Session
        let host: HostRef
        let refusal: ArchiveRefusal?
        var id: SessionID { session.id }
    }

    struct RemoveProject: Identifiable {
        let confirmation: RemoveProjectConfirmation
        let host: HostRef
        var id: ProjectID { confirmation.projectID }
    }

    var runningWork: Archive?
    var uncommitted: Archive?
    var removeProject: RemoveProject?
    var kept: RemoveProjectKept?
    /// Sessions with an Archive in flight: a second tap sends nothing.
    @ObservationIgnored var archiving: Set<SessionID> = []

    var isPresenting: Bool { runningWork != nil || uncommitted != nil || removeProject != nil || kept != nil }

    enum Kind: Hashable { case runningWork, uncommitted, removeProject, kept }

    /// The question that shows next (one at a time).
    var pending: Kind? { [Kind.runningWork, .uncommitted, .removeProject, .kept].first(where: has) }

    func has(_ kind: Kind) -> Bool {
        switch kind {
        case .runningWork: runningWork != nil
        case .uncommitted: uncommitted != nil
        case .removeProject: removeProject != nil
        case .kept: kept != nil
        }
    }

    /// Drops the questions about what is gone: all but `kept` when another host shows; a session's or project's once
    /// the (connected) host no longer has it. Nil = not connected: nothing is known gone.
    func reconcile(shown: HostRef?, sessions: Set<SessionID>?, projects: Set<ProjectID>?) {
        func keeps(_ archive: Archive?) -> Bool {
            guard let archive else { return true }
            return archive.host == shown && sessions.map { $0.contains(archive.session.id) } != false
        }
        if !keeps(runningWork) { runningWork = nil }
        if !keeps(uncommitted) { uncommitted = nil }
        if let request = removeProject,
           request.host != shown || projects.map({ $0.contains(request.confirmation.projectID) }) == false {
            removeProject = nil
        }
    }
}

extension View {
    /// The scene's Archive and Remove Project questions (ids as the Mac's), one at a time, shown only while `eligible`
    /// (nothing else of the shell's up) and the window presents nothing else (`WindowPresentationProbe`, as the
    /// approval sheets wait): UIKit refuses a second modal and the question would stay unseen. Each button clears its
    /// question before acting (it can't be answered twice); Cancel sends nothing.
    func sessionControlDialogs(
        _ prompts: SessionControlPrompts, eligible: Bool, actions: @escaping @MainActor () -> IOSPaletteActions
    ) -> some View {
        modifier(SessionControlDialogs(prompts: prompts, eligible: eligible, actions: actions))
    }
}

private struct SessionControlDialogs: ViewModifier {
    @Bindable var prompts: SessionControlPrompts
    let eligible: Bool
    let actions: @MainActor () -> IOSPaletteActions

    /// The question up now (kept while it dismisses: a later one waits for the window).
    @State private var shown: SessionControlPrompts.Kind?
    @State private var probe = WindowPresentationProbe()
    @State private var windowFree = false
    /// Titles held through the dismissal (the question clears first: a nil title would flash blank).
    @State private var removeTitle = ""
    @State private var refusalTitle = ""
    @State private var keptTitle = ""

    func body(content: Content) -> some View {
        content
            .background(WindowPresentationProbe.Anchor(probe: probe))
            .confirmationDialog(
                SessionControls.runningWorkTitle, isPresented: present(.runningWork, \.runningWork), titleVisibility: .visible,
                presenting: prompts.runningWork
            ) { request in
                // One choice (#749), as on the Mac: a pooled worktree goes back to the pool.
                Button("Archive", role: .destructive) {
                    prompts.runningWork = nil
                    actions().archive(request.session, step: .stopWork, on: request.host)
                }
                .accessibilityIdentifier("archive-confirm")
                Button("Cancel", role: .cancel) { prompts.runningWork = nil }
                    .accessibilityIdentifier("archive-cancel")
            } message: { request in
                Text(SessionControls.runningWorkMessage(request.session))
            }
            .alert(Text(refusalTitle), isPresented: present(.uncommitted, \.uncommitted), presenting: prompts.uncommitted) { request in
                Button(request.refusal?.confirmLabel ?? "Archive", role: .destructive) {
                    prompts.uncommitted = nil
                    actions().archive(request.session, step: .force, on: request.host)
                }
                .accessibilityIdentifier("archive-refusal-confirm")
                Button("Cancel", role: .cancel) { prompts.uncommitted = nil }
                    .accessibilityIdentifier("archive-refusal-cancel")
            } message: { request in
                Text(request.refusal?.message ?? "")
            }
            .confirmationDialog(
                Text(removeTitle), isPresented: present(.removeProject, \.removeProject), titleVisibility: .visible,
                presenting: prompts.removeProject
            ) { request in
                Button("Remove", role: .destructive) { remove(request, worktrees: false) }
                    .accessibilityIdentifier("remove-project-confirm")
                if request.confirmation.hasOwnedWorktrees {
                    Button("Remove and Delete Worktrees", role: .destructive) { remove(request, worktrees: true) }
                        .accessibilityIdentifier("remove-project-confirm-worktrees")
                }
                Button("Cancel", role: .cancel) { prompts.removeProject = nil }
                    .accessibilityIdentifier("remove-project-cancel")
            } message: { request in
                Text(request.confirmation.message)
            }
            .alert(Text(keptTitle), isPresented: present(.kept, \.kept), presenting: prompts.kept) { _ in
                Button("OK") { prompts.kept = nil }
                    .accessibilityIdentifier("remove-project-kept")
            } message: { kept in
                Text(kept.message)
            }
            .onChange(of: prompts.removeProject?.confirmation.title) { _, title in if let title { removeTitle = title } }
            .onChange(of: prompts.uncommitted?.refusal?.title) { _, title in if let title { refusalTitle = title } }
            .onChange(of: prompts.kept?.title) { _, title in if let title { keptTitle = title } }
            .onChange(of: prompts.pending, initial: true) { promote() }
            .onChange(of: eligible) { promote() }
            .onChange(of: windowFree) { promote() }
            .task(id: waiting) { await watchWindow() }
    }

    /// A question waits for its turn.
    private var waiting: Bool { shown == nil && prompts.pending != nil }

    /// Ends a shown question that was answered or dropped, then shows the next once nothing else is up.
    private func promote() {
        if let shown, !prompts.has(shown) { self.shown = nil }
        guard shown == nil, let next = prompts.pending, eligible, windowFree else { return }
        // Read before the dialog shows (a title set the same pass would show blank).
        if let title = prompts.removeProject?.confirmation.title { removeTitle = title }
        if let title = prompts.uncommitted?.refusal?.title { refusalTitle = title }
        if let title = prompts.kept?.title { keptTitle = title }
        shown = next
    }

    /// Nothing tells a view that another one's presentation ended: look twice a second while a question waits.
    private func watchWindow() async {
        guard waiting else { return }
        while !Task.isCancelled {
            windowFree = !probe.windowPresents
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    private func remove(_ request: SessionControlPrompts.RemoveProject, worktrees: Bool) {
        prompts.removeProject = nil
        actions().confirmRemoveProject(request, removeWorktrees: worktrees)
    }

    /// Up while it is the shown question; a dismissal (swipe, tap outside) clears it.
    private func present<Value>(
        _ kind: SessionControlPrompts.Kind, _ key: ReferenceWritableKeyPath<SessionControlPrompts, Value?>
    ) -> Binding<Bool> {
        Binding(get: { shown == kind && prompts[keyPath: key] != nil }, set: { if !$0 { prompts[keyPath: key] = nil } })
    }
}
