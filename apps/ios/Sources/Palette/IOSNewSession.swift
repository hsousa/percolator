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

    /// The draft's page, its callbacks set for this scene (each palette open sets them again).
    private static func wire(_ draft: NewSessionDraft, shell: PaletteShell) -> PalettePage {
        let host = draft.host
        let showing = { [weak draft] () -> PaletteModel? in
            guard let draft, let model = shell.currentPalette(), model.newSession === draft else { return nil }
            return model
        }
        let progress = Progress()
        // A commit closes the palette at once; its answer then still opens the session.
        draft.onCommitted = {
            guard let model = showing() else { return }
            progress.committed = true
            model.close()
        }
        // The session is listed before the answer: shown now (the prompt start and naming follow).
        draft.onListed = { session in
            guard progress.committed || showing() != nil, shell.shownHost?.ref == host else { return }
            progress.listed = session.id
            shell.show(session.id, on: host)
        }
        draft.onCreated = { created, prompt in
            let wasCommitted = progress.committed
            progress.committed = false
            guard wasCommitted || showing() != nil else { return }
            showing()?.close()
            guard shell.shownHost?.ref == host else { return }
            let session = created.session.id
            if progress.listed != session { shell.show(session, on: host) }
            progress.listed = nil
            // Its first prompt couldn't start: the prompt goes back to the core agent's composer, the reason in the alert.
            guard let error = created.promptError, let agent = created.session.coreAgentID else { return }
            if let prompt { shell.scene.setDraft(prompt, for: agent) }
            shell.showError(ErrorMessage.text(for: error))
        }
        draft.onRefused = { text in
            progress.committed = false
            if showing() == nil { shell.showError(text) }
        }
        return draft.page
    }
}
