import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The questions Archive and Remove Project ask in one scene (#439), set by the row and header menus and the palette
/// (`IOSPaletteActions`), presented by `ShellView` (`sessionControlDialogs`). What to ask and send: Client `ArchiveFlow`
/// (#1270) and PercolatorUI `RemoveProjectFlow`, the Mac's rules.
@MainActor @Observable final class SessionControlPrompts {
    /// An Archive the daemon refused with a question (`ArchiveFlow.Question`): the request so far, which the answer adds
    /// to and sends again (`answered`).
    struct Archive: Identifiable {
        let session: Session
        let host: HostRef
        let flow: ArchiveFlow
        /// The parent's own losses' wording (`parentLosses`).
        let refusal: ArchiveRefusal?
        /// The children questions' alert (#1270).
        let childPrompt: ChildArchivePrompt?
        /// The merge queue question (#1593): the session's own work, or its children's.
        let queuedPrompt: QueuedArchivePrompt?
        var id: SessionID { session.id }

        init(
            session: Session, host: HostRef, flow: ArchiveFlow? = nil, refusal: ArchiveRefusal?, childPrompt: ChildArchivePrompt? = nil,
            queuedPrompt: QueuedArchivePrompt? = nil
        ) {
            self.session = session
            self.host = host
            self.flow = flow ?? ArchiveFlow(sessionID: session.id)
            self.refusal = refusal
            self.childPrompt = childPrompt
            self.queuedPrompt = queuedPrompt
        }

        /// The request to send after `answer`; the earlier answers stay.
        func answered(_ answer: ArchiveFlow.Answer) -> ArchiveFlow {
            var next = flow
            next.apply(answer)
            return next
        }
    }

    struct RemoveProject: Identifiable {
        let confirmation: RemoveProjectConfirmation
        let host: HostRef
        var id: ProjectID { confirmation.projectID }
    }

    /// #1593: the session's own work is in the merge queue, or its children's.
    var queued: Archive?
    var queuedChildren: Archive?
    /// #1270: the parent's unfinished children (Keep Running / Archive Them / Cancel), then what archiving them loses.
    var children: Archive?
    var childLosses: Archive?
    var runningWork: Archive?
    var uncommitted: Archive?
    var removeProject: RemoveProject?
    var kept: RemoveProjectKept?
    /// Sessions with an Archive in flight: a second tap sends nothing.
    @ObservationIgnored var archiving: Set<SessionID> = []

    var isPresenting: Bool { pending != nil }

    enum Kind: Hashable, CaseIterable { case queued, queuedChildren, children, childLosses, runningWork, uncommitted, removeProject, kept }

    /// The question that shows next (one at a time).
    var pending: Kind? { Kind.allCases.first(where: has) }

    func has(_ kind: Kind) -> Bool {
        switch kind {
        case .queued: queued != nil
        case .queuedChildren: queuedChildren != nil
        case .children: children != nil
        case .childLosses: childLosses != nil
        case .runningWork: runningWork != nil
        case .uncommitted: uncommitted != nil
        case .removeProject: removeProject != nil
        case .kept: kept != nil
        }
    }

    /// A question about `session`'s Archive is up: a fresh Archive of it would replace it (and its answers).
    func asks(about session: SessionID) -> Bool {
        [queued, queuedChildren, children, childLosses, runningWork, uncommitted].contains { $0?.session.id == session }
    }

    /// Sets the question a refused Archive of `session` asks, carrying `flow`, the request it refused.
    func ask(_ question: ArchiveFlow.Question, about session: Session, on host: HostRef, flow: ArchiveFlow, error: any Error) {
        switch question {
        case .children(let prompt): children = Archive(session: session, host: host, flow: flow, refusal: nil, childPrompt: prompt)
        case .childLosses(let prompt): childLosses = Archive(session: session, host: host, flow: flow, refusal: nil, childPrompt: prompt)
        case .runningWork: runningWork = Archive(session: session, host: host, flow: flow, refusal: nil)
        case .parentLosses: uncommitted = Archive(session: session, host: host, flow: flow, refusal: ArchiveRefusal(error, session: session))
        }
    }

    /// Sets the merge queue question of a refused Archive (`ArchiveFlow.queuedPrompt`).
    func ask(_ prompt: QueuedArchivePrompt, about session: Session, on host: HostRef, flow: ArchiveFlow) {
        let request = Archive(session: session, host: host, flow: flow, refusal: nil, queuedPrompt: prompt)
        if prompt.children.isEmpty { queued = request } else { queuedChildren = request }
    }

    /// `archive-queued-<when-landed|remove|cancel>`, as the Mac's.
    static func queuedButtonID(_ button: QueuedArchivePrompt.Button) -> String {
        switch button.choice {
        case .whenLanded: "archive-queued-when-landed"
        case .removeAndArchive: "archive-queued-remove"
        case .cancel: "archive-queued-cancel"
        }
    }

    /// A children alert button's id: `archive-children-<keep|archive|cancel>`, `archive-child-losses-<discard|cancel>`.
    static func buttonID(of kind: Kind) -> (ChildArchivePrompt.Button) -> String {
        let prefix = kind == .childLosses ? "archive-child-losses-" : "archive-children-"
        return { button in
            switch button.answer {
            case .keepChildren: prefix + "keep"
            case .archiveChildren: prefix + "archive"
            case .discardChildrenWork: prefix + "discard"
            case .stopWork: prefix + "stop"
            case .force: prefix + "force"
            case .removeFromQueue: prefix + "remove-from-queue"
            case nil: prefix + "cancel"
            }
        }
    }

    /// Drops the questions about what is gone: all but `kept` when another host shows; a session's or project's once
    /// the (connected) host no longer has it. Nil = not connected: nothing is known gone.
    func reconcile(shown: HostRef?, sessions: Set<SessionID>?, projects: Set<ProjectID>?) {
        func keeps(_ archive: Archive?) -> Bool {
            guard let archive else { return true }
            return archive.host == shown && sessions.map { $0.contains(archive.session.id) } != false
        }
        if !keeps(queued) { queued = nil }
        if !keeps(queuedChildren) { queuedChildren = nil }
        if !keeps(children) { children = nil }
        if !keeps(childLosses) { childLosses = nil }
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
    @State private var queuedTitle = ""
    @State private var queuedChildrenTitle = ""
    @State private var childrenTitle = ""
    @State private var lossesTitle = ""

    func body(content: Content) -> some View {
        content
            .background(WindowPresentationProbe.Anchor(probe: probe))
            .alert(Text(queuedTitle), isPresented: present(.queued, \.queued), presenting: prompts.queued) { request in
                queuedButtons(request, \.queued)
            } message: { request in
                Text(request.queuedPrompt?.message ?? "")
            }
            .alert(
                Text(queuedChildrenTitle), isPresented: present(.queuedChildren, \.queuedChildren), presenting: prompts.queuedChildren
            ) { request in
                queuedButtons(request, \.queuedChildren)
            } message: { request in
                Text(request.queuedPrompt?.message ?? "")
            }
            .alert(Text(childrenTitle), isPresented: present(.children, \.children), presenting: prompts.children) { request in
                childButtons(request, kind: .children)
            } message: { request in
                Text(request.childPrompt?.message ?? "")
            }
            .alert(Text(lossesTitle), isPresented: present(.childLosses, \.childLosses), presenting: prompts.childLosses) { request in
                childButtons(request, kind: .childLosses)
            } message: { request in
                Text(request.childPrompt?.message ?? "")
            }
            .confirmationDialog(
                SessionControls.runningWorkTitle, isPresented: present(.runningWork, \.runningWork), titleVisibility: .visible,
                presenting: prompts.runningWork
            ) { request in
                // One choice (#749), as on the Mac: a pooled worktree goes back to the pool.
                Button("Archive", role: .destructive) {
                    prompts.runningWork = nil
                    actions().archive(request.session, flow: request.answered(.stopWork), on: request.host)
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
                    actions().archive(request.session, flow: request.answered(.force), on: request.host)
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
            .onChange(of: prompts.queued?.queuedPrompt?.title) { _, title in if let title { queuedTitle = title } }
            .onChange(of: prompts.queuedChildren?.queuedPrompt?.title) { _, title in if let title { queuedChildrenTitle = title } }
            .onChange(of: prompts.children?.childPrompt?.title) { _, title in if let title { childrenTitle = title } }
            .onChange(of: prompts.childLosses?.childPrompt?.title) { _, title in if let title { lossesTitle = title } }
            .onChange(of: prompts.pending, initial: true) { promote() }
            .onChange(of: eligible) { promote() }
            .onChange(of: windowFree) { promote() }
            .task(id: waiting) { await watchWindow() }
    }

    /// A question waits for its turn.
    private var waiting: Bool { shown == nil && prompts.pending != nil }

    /// Ends a shown question that was answered or dropped, then shows the next once nothing else is up.
    private func promote() {
        if let shown, !prompts.has(shown) {
            self.shown = nil
            // It still animates out: the next one, perhaps the same alert again, waits until the window was seen free.
            windowFree = false
        }
        guard shown == nil, let next = prompts.pending, eligible, windowFree else { return }
        // Read before the dialog shows (a title set the same pass would show blank).
        if let title = prompts.removeProject?.confirmation.title { removeTitle = title }
        if let title = prompts.uncommitted?.refusal?.title { refusalTitle = title }
        if let title = prompts.kept?.title { keptTitle = title }
        if let title = prompts.queued?.queuedPrompt?.title { queuedTitle = title }
        if let title = prompts.queuedChildren?.queuedPrompt?.title { queuedChildrenTitle = title }
        if let title = prompts.children?.childPrompt?.title { childrenTitle = title }
        if let title = prompts.childLosses?.childPrompt?.title { lossesTitle = title }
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

    /// The children alert's buttons (`ChildArchivePrompt.buttons`, in order): each clears its question, then an answer
    /// sends the request with it added; Cancel sends nothing.
    @ViewBuilder private func childButtons(_ request: SessionControlPrompts.Archive, kind: SessionControlPrompts.Kind) -> some View {
        let key: ReferenceWritableKeyPath<SessionControlPrompts, SessionControlPrompts.Archive?> = kind == .childLosses ? \.childLosses : \.children
        ForEach(request.childPrompt?.buttons ?? [], id: \.label) { button in
            Button(button.label, role: Self.role(button.role)) {
                prompts[keyPath: key] = nil
                if let answer = button.answer { actions().archive(request.session, flow: request.answered(answer), on: request.host) }
            }
            .accessibilityIdentifier(SessionControlPrompts.buttonID(of: kind)(button))
        }
    }

    /// The merge queue question's buttons, in order; each clears it before acting.
    @ViewBuilder private func queuedButtons(
        _ request: SessionControlPrompts.Archive, _ key: ReferenceWritableKeyPath<SessionControlPrompts, SessionControlPrompts.Archive?>
    ) -> some View {
        ForEach(request.queuedPrompt?.buttons ?? [], id: \.label) { button in
            Button(button.label, role: Self.role(button.role)) {
                prompts[keyPath: key] = nil
                actions().answer(button.choice, request)
            }
            .accessibilityIdentifier(SessionControlPrompts.queuedButtonID(button))
        }
    }

    private static func role(_ role: ChildArchivePrompt.Button.Role) -> ButtonRole? {
        switch role {
        case .plain: nil
        case .destructive: .destructive
        case .cancel: .cancel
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
