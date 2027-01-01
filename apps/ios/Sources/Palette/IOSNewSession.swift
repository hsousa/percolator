import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// New Session on iOS (#1083): the scene's per-host draft (`NewSessionDrafts`, project per its rule) as a palette page,
/// or the project step when there is nothing to go on. A create closes the palette and selects the session, only while
/// a palette still shows that draft and the scene still shows that host (#267).
@MainActor enum IOSNewSession {
    /// The page for a New Session on `host` (on `requested`, a project header's `+`); nil while the host isn't connected
    /// or has no project.
    static func page(shell: PaletteShell, requested: ProjectID?, on host: HostRef) -> PalettePage? {
        guard let store = shell.connection(host)?.store, case .connected = store.connection else { return nil }
        if let draft = shell.newSessionDrafts.draft(on: host, source: store, requested: requested, selected: selected(shell, store, host)) {
            return wire(draft, shell: shell)
        }
        guard !store.projects.isEmpty else { return nil }
        let drafts = shell.newSessionDrafts
        return NewSessionDrafts.projectStep(store.projects, on: host) { project in
            drafts.draft(on: host, source: store, project: project).map { wire($0, shell: shell) }
        }
    }

    /// New Session on an issue (#1617): its own draft, in the project whose remote is the issue's repository, or the project
    /// step first when none or several are (`WorkItemProject`). A draft the person wrote in reopens where it was.
    static func issuePage(shell: PaletteShell, item: WorkItem, title: String?, tabProject: ProjectID, on host: HostRef) -> PalettePage? {
        guard let store = shell.connection(host)?.store, case .connected = store.connection else { return nil }
        let drafts = shell.workItemDrafts
        let open: @MainActor @Sendable (ProjectID) -> PalettePage? = { project in
            drafts.draft(for: item, title: title, on: host, source: store, project: project).map { wire($0, shell: shell) }
        }
        if let kept = drafts.project(of: item, on: host, source: store) { return open(kept) }
        switch WorkItemProject.resolve(item, tabProject: tabProject, projects: store.projects) {
        case .project(let project): return open(project)
        case .choose(let projects): return NewSessionDrafts.projectStep(projects, on: host, open: open)
        }
    }

    /// New Agent's page for `session` (#1454), pushed by Open… or opened from the workspace: the scene's draft for it. The
    /// agent's tab shows (in `region`, nil: main) once listed, while the scene still shows that session.
    static func agentPage(shell: PaletteShell, in session: SessionID, region: LayoutRegion?, on host: HostRef) -> PalettePage? {
        guard let connection = shell.connection(host), case .connected = connection.store.connection,
              let target = connection.store.session(session), target.status != .archived else { return nil }
        let draft = shell.newAgentDrafts.draft(in: target, on: host, source: connection.store)
        draft.region = region
        let (showing, progress) = wireCommit(draft, shell: shell)
        let isShown = { shell.shownHost?.ref == host && shell.scene.sessionIDOnScreen(in: connection.store) == session }
        draft.onAgentListed = { [weak draft] agent, listed in
            guard progress.committed || showing() != nil, isShown() else { return }
            let region = draft?.region
            Task { await shell.workspace(listed, on: connection).showAdded(agent, in: listed, region: region) }
        }
        draft.onCreated = { created, prompt in
            progress.committed = false
            showing()?.close()
            showStartError(of: created, prompt: prompt, on: host, shell: shell)
        }
        return draft.page
    }

    /// The first prompt couldn't start: it goes back to its agent's composer, the reason in the alert. `onAnyHost`: a session
    /// started in the background, whichever host the scene shows by then.
    private static func showStartError(
        of created: CreatedSession, prompt: String?, on host: HostRef, shell: PaletteShell, onAnyHost: Bool = false
    ) {
        guard onAnyHost || shell.shownHost?.ref == host, let error = created.promptError, let agent = created.agentID else { return }
        if let prompt { shell.drafts.seed(prompt, for: agent, on: host, scene: shell.$scene) }
        shell.showError(ErrorMessage.text(for: error))
    }

    /// The project the scene shows on `host`: its selected session's, else its selected project.
    private static func selected(_ shell: PaletteShell, _ store: DaemonStore, _ host: HostRef) -> ProjectID? {
        guard shell.shownHost?.ref == host else { return nil }
        return shell.scene.selectedSession.flatMap { store.session($0)?.projectID } ?? shell.scene.selectedProject
    }

    /// Whether the palette was closed by a commit whose answer is pending, and the session a listing already selected.
    @MainActor private final class Progress {
        var committed = false
        var listed: SessionID?
    }

    /// What both composers' pages share: a commit closes the palette at once (its answer still opens what it made), and a
    /// refusal the palette no longer shows goes to the alert.
    private static func wireCommit(
        _ draft: NewSessionDraft, shell: PaletteShell
    ) -> (showing: @MainActor () -> PaletteModel?, progress: Progress) {
        let showing = { @MainActor [weak draft] () -> PaletteModel? in
            guard let draft, let model = shell.currentPalette(), model.newSession === draft else { return nil }
            return model
        }
        let progress = Progress()
        draft.onCommitted = {
            guard let model = showing() else { return }
            progress.committed = true
            model.close()
        }
        draft.onRefused = { [weak draft] text in
            progress.committed = false
            if let draft { shell.newSessionDrafts.noteRefused(draft) }
            if showing() == nil { shell.showError(text) }
        }
        return (showing, progress)
    }

    /// The draft's page, its callbacks set for this scene (each palette open sets them again).
    private static func wire(_ draft: NewSessionDraft, shell: PaletteShell) -> PalettePage {
        let host = draft.host
        let (showing, progress) = wireCommit(draft, shell: shell)
        // The session is listed before the answer: shown now (the prompt start and naming follow).
        draft.onListed = { session in
            guard progress.committed || showing() != nil, shell.shownHost?.ref == host else { return }
            progress.listed = session.id
            shell.show(session.id, on: host)
        }
        draft.onCreated = { [weak draft] created, prompt in
            let wasCommitted = progress.committed
            progress.committed = false
            guard wasCommitted || showing() != nil else { return }
            showing()?.close()
            if draft?.createdInBackground == true { return showStartError(of: created, prompt: prompt, on: host, shell: shell, onAnyHost: true) }
            guard shell.shownHost?.ref == host else { return }
            let session = created.session.id
            if progress.listed != session { shell.show(session, on: host) }
            progress.listed = nil
            showStartError(of: created, prompt: prompt, on: host, shell: shell)
        }
        return draft.page
    }
}
