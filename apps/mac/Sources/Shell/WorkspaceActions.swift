import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// Turns a view's intent into daemon calls, selecting what it opened and reporting errors in the window's alert.
/// Nothing is applied locally: the layout only ever changes through the daemon's `session.upserted`.
@MainActor
struct WorkspaceActions {
    let store: DaemonStore
    let scene: SceneModel

    /// A new terminal, in `region` (nil or bottom: where the daemon adds it; else moved there, #1428), revealed.
    func openTerminal(in session: Session, region: LayoutRegion? = nil) async {
        do {
            let opened = try await store.openTerminal(session: session.id)
            // Before the panel can appear, so the terminal's first render already wants focus.
            scene.willOpenTerminal(opened.id, in: session)
            // The daemon adds the terminal's tab to the bottom region but does not un-collapse it: reveal the panel.
            let ops: [LayoutOp] = region.map { $0 == .bottom ? [] : NewTabKind.placeTerminalOps(.terminal(opened.id), in: $0, layout: session.effectiveLayout) } ?? []
            let updated = try await store.applyLayout(ops.isEmpty ? [.setCollapsed(.bottom, false)] : ops, to: session.id)
            scene.didOpenTerminal(opened.id, in: updated)
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
        }
    }

    /// Opens the Diff tab (side, #666) or focuses it where it is; `path` scrolls this window's cards to that changed file
    /// (Files' Open in Diff, the transcript's Open in Diff Pane), keeping the rest of the window's review.
    func openDiff(in session: Session, selecting path: String? = nil, region: LayoutRegion? = nil) async {
        if let path { scene.diffReviews[session.id, default: DiffReviewState()].openInDiff(path) }
        await openSingleton(.diff, in: session, region: region)
    }

    /// Opens the session's Files tab (in `region`, else its usual one), or focuses it when it is open already.
    func openFiles(in session: Session, region: LayoutRegion? = nil) async {
        await openSingleton(.files, in: session, region: region)
    }

    /// Opens a browser tab (`browser.open`; empty `url`: a new tab), or the session's tab already on `url`, where the daemon
    /// puts it (`SessionLayout.openingRegion`: `region`, else beside the session's browser tabs, else side), and selects and
    /// focuses it. A refusal shows in the window's alert.
    @discardableResult
    func openBrowser(url: String = "", region: LayoutRegion? = nil, in session: Session) async -> BrowserTabID? {
        await openSideTab(Surface.browser, region: region, in: session) {
            try await store.openBrowser(session: session.id, url: url, region: region)
        }
    }

    /// Opens a simulator tab (`simulator.openTab`; nil `udid`: no device chosen yet) in `region` (nil: beside the
    /// session's simulator tabs, else side; `SessionLayout.openingRegion`), and selects and focuses it. A refusal shows in the window's alert.
    @discardableResult
    func openSimulator(udid: String? = nil, region: LayoutRegion? = nil, in session: Session) async -> SimulatorTabID? {
        await openSideTab(Surface.simulator, region: region, in: session) {
            try await store.openSimulatorTab(session: session.id, udid: udid, region: region)
        }
    }

    /// Opens a file preview tab (`preview.open`, #476), or the session's tab already on that file, in `region` (nil: beside
    /// the session's preview tabs, else side; `SessionLayout.openingRegion`), and selects and focuses it. `path` as `files.read` takes it. A refusal shows in the window's
    /// alert.
    @discardableResult
    func openPreview(path: String, region: LayoutRegion? = nil, in session: Session) async -> PreviewTabID? {
        await openSideTab(Surface.preview, region: region, in: session) {
            try await store.openPreviewTab(session: session.id, path: path, region: region).id
        }
    }

    /// A daemon-opened tab (browser, simulator, preview): asks with `open`, then selects and focuses it where it lands (the
    /// session event may not be here yet: `SessionLayout.openingRegion`, the daemon's rule). A refusal shows in the window's alert.
    private func openSideTab<ID>(
        _ surface: (ID) -> Surface, region: LayoutRegion?, in session: Session, open: () async throws -> ID
    ) async -> ID? {
        do {
            let id = try await open()
            // The daemon's answer may beat its session event: the same rule on the layout this window has.
            let layout = store.session(session.id)?.effectiveLayout ?? session.effectiveLayout
            let placed = layout.openingRegion(for: surface(id), named: region)
            scene.willOpen(surface(id), in: placed, session: session.id)
            return id
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
            return nil
        }
    }

    /// A preview's Reveal in Files Tab: `path` (workspace-relative) selected in this window's Files tab with its folders
    /// expanded, opening the tab (or focusing it). An open tab picks it up through `scene.filesReveals`.
    func revealInFiles(_ path: String, in session: Session) async {
        scene.setFilesState(scene.filesState(for: session.id).revealing(path), for: session.id)
        scene.filesReveals[session.id] = path
        await openFiles(in: session)
    }

    /// The device a simulator tab shows (`simulator.setTabDevice`); the change arrives with the session. A refusal shows
    /// in the window's alert.
    func setSimulatorDevice(_ tab: SimulatorTabID, udid: String, in session: Session) async {
        do {
            try await store.setSimulatorTabDevice(tab, udid: udid, session: session.id)
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
        }
    }

    /// Shows `agent`'s tab in this window (#394: a simulator screenshot just landed in its draft): un-collapses its
    /// region and selects and focuses it. A tab already on screen, a session gone or an agent tab its layout lacks
    /// changes nothing (agent tabs are never opened: the daemon never closes them).
    func revealAgent(_ agent: AgentID, in sessionID: SessionID) async {
        guard let session = store.session(sessionID) else { return }
        let surface = Surface.agent(agent)
        let layout = session.effectiveLayout
        guard let region = layout.region(of: surface) else { return }
        if !layout.isCollapsed(region), scene.selection(in: session)[region] == surface { return }
        await show(surface, in: session)
    }

    /// Shows and focuses `agent`'s tab for a transcript jump (#871): a closed one opens, a collapsed region shows. An
    /// archived session's layout can't change: only a tab already on screen is selected, else the window says why.
    /// False: the tab couldn't be shown.
    @discardableResult
    func openAgentTab(_ agent: AgentID, in session: Session) async -> Bool {
        let surface = Surface.agent(agent)
        let layout = session.effectiveLayout
        var target = session
        if session.status == .archived {
            guard let region = layout.region(of: surface), !layout.isCollapsed(region) else {
                scene.errorMessage = String(localized: "Restore \(session.name) to open that agent's tab.")
                return false
            }
        } else {
            let ops = TabOpening.ops(for: surface, in: layout)
            if !ops.isEmpty {
                do {
                    target = try await store.applyLayout(ops, to: session.id)
                } catch {
                    scene.errorMessage = ErrorMessage.text(for: error)
                    return false
                }
            }
        }
        scene.select(surface, in: target)
        return true
    }

    /// Selects and focuses `surface`, revealing its region first when it is collapsed.
    func show(_ surface: Surface, in session: Session) async {
        var target = session
        if let region = session.effectiveLayout.region(of: surface), session.effectiveLayout.isCollapsed(region) {
            do {
                target = try await store.applyLayout(.setCollapsed(region, false), to: session.id)
            } catch {
                scene.errorMessage = ErrorMessage.text(for: error)
                return
            }
        }
        scene.select(surface, in: target)
    }

    /// True when the daemon accepted the change.
    @discardableResult
    func setCollapsed(_ region: LayoutRegion, _ collapsed: Bool, in session: Session) async -> Bool {
        await apply(.setCollapsed(region, collapsed), to: session, selecting: nil) != nil
    }

    /// The daemon's updated session, or nil when it refused (the error is already shown).
    func setFraction(_ region: LayoutRegion, _ fraction: Double, in session: Session) async -> Session? {
        await apply(.setFraction(region, fraction), to: session, selecting: nil)
    }

    /// Opens the agent's Tasks tab, or focuses it when it is open already, optionally with one task selected.
    func openTasks(agent: AgentID, selecting key: String? = nil, region: LayoutRegion? = nil, in session: Session) async {
        // A provider without background tasks has no Tasks tab to open.
        let provider = session.agents.first { $0.id == agent }?.resolvedProvider
        guard TasksGating.isEnabled(provider: store.providerInfo(for: provider)) else { return }
        let surface = Surface.tasks(agent)
        var target = session
        let ops = TabOpening.ops(for: surface, in: session.effectiveLayout, named: region)
        if !ops.isEmpty {
            do {
                target = try await store.applyLayout(ops, to: session.id)
            } catch {
                // Nothing was opened, so the task is not selected either.
                scene.errorMessage = ErrorMessage.text(for: error)
                return
            }
        }
        if let key { scene.tasksModel(for: agent).select(key) }
        scene.select(surface, in: target)
    }

    /// Restores an archived session, expands its collapsed sidebar group and selects it. The refusal's text (nil on success) is for the caller to show inline (the
    /// project page's history), never the window's alert; `worktreeMissing` leaves the session archived.
    func restore(_ id: SessionID) async -> String? {
        do {
            let restored = try await store.unarchiveSession(id)
            scene.expandGroup(containing: restored, in: store.sidebar, projects: store.projects)
            scene.selectedSessionID = restored.id
            return nil
        } catch {
            return ErrorMessage.text(for: error)
        }
    }

    /// A tab a session holds at most one of (Home, Settings, Files): opened through the daemon unless open and visible.
    private func openSingleton(_ surface: Surface, in session: Session, region: LayoutRegion? = nil) async {
        var target = session
        let ops = TabOpening.ops(for: surface, in: session.effectiveLayout, named: region)
        if !ops.isEmpty {
            do {
                target = try await store.applyLayout(ops, to: session.id)
            } catch {
                scene.errorMessage = ErrorMessage.text(for: error)
                return
            }
        }
        scene.select(surface, in: target)
    }

    /// How long an archived session's row stays after the window switched away from it, before it fades out.
    static let archiveFadeDelay: Duration = .milliseconds(150)

    /// Archive (sidebar, palette, unavailable-provider banner, surface), without asking (#836, #1269): the first
    /// `ArchiveFlow` request; only the daemon's refusals ask (`archive(_:flow:)`).
    func requestArchive(_ session: Session) async {
        await archive(session, flow: ArchiveFlow(sessionID: session.id))
    }

    /// The person's answer to an archive question: added to the request so far and sent again.
    func answer(_ answer: ArchiveFlow.Answer, session: Session, flow: ArchiveFlow) async {
        var flow = flow
        flow.apply(answer)
        await archive(session, flow: flow)
    }

    /// Sends `flow`'s request (#1268: never asks for the worktree's removal, #749). Each refusal asks with the request
    /// kept, so answers accumulate (`answer`): `hasChildren`/`childrenWouldLoseWork` through `scene.childArchive`
    /// (Keep Running / Archive Them, then the children's losses), `workRunning` through `scene.confirmingArchive`
    /// (`stopWork`: stops the work, keeps refusing uncommitted changes), the parent's uncommitted changes or unmerged
    /// branch (`ArchiveRefusal`) through `scene.dirtyArchive` (`force`). One archive per session at a time
    /// (`scene.archiving`): a second click while one is in flight sends nothing. The id stays in `scene.archiving` (the
    /// sidebar keeps the row) until the window has switched away from the session: its row then fades out on its own
    /// frame, whether the daemon's answer or its `session.upserted` came first.
    func archive(_ asked: Session, flow: ArchiveFlow) async {
        // An answer comes after the question was up: the store's copy is current (its agents, name).
        let session = store.session(asked.id) ?? asked
        guard scene.archiving.insert(session.id).inserted else { return }
        defer { scene.archiving.remove(session.id) }
        do {
            _ = try await store.archiveSession(flow.params)
        } catch {
            ask(about: error, archiving: session, flow: flow)
            return
        }
        // The daemon's answer may precede its `session.upserted`: the archived one is never live, whatever the mirror says.
        let wasShown = scene.isSelected(session.id)
        scene.didArchive(session.id, project: session.projectID, agents: session.agents.map(\.id)) { [store] selection in
            store.isLive(selection, archived: session.id)
        }
        // Switching the window to another session is heavy enough to swallow a fade started in the same frame.
        if wasShown { try? await Task.sleep(for: Self.archiveFadeDelay) }
    }

    /// The question an archive refusal asks (`ArchiveFlow.question`), with the request so far; any other error is shown.
    private func ask(about error: any Error, archiving session: Session, flow: ArchiveFlow) {
        switch ArchiveFlow.question(for: error, sessionName: session.name) {
        case .children(let prompt), .childLosses(let prompt):
            scene.childArchive = SceneModel.ChildArchive(session: session, flow: flow, prompt: prompt)
        case .runningWork: scene.confirmingArchive = SceneModel.ArchiveAsk(session: session, flow: flow)
        case .parentLosses:
            // `workspaceDirty`/`branchUnmerged`: the codes `ArchiveRefusal` words, so never nil here.
            if let refusal = ArchiveRefusal(error, session: session) {
                scene.dirtyArchive = SceneModel.PendingArchive(session: session, refusal: refusal, flow: flow)
            } else {
                scene.errorMessage = ErrorMessage.text(for: error)
            }
        case nil: scene.errorMessage = ErrorMessage.text(for: error)
        }
    }

    /// Removes the project (after `scene.confirmingRemoveProject` asked), forcing only the work the dialog named. Work
    /// that started after it opened (`sessionBusy`) asks again with fresh counts, or a sentence saying work started when
    /// the mirror shows none yet, and that dialog always forces (`afterBusy`); kept worktrees show in
    /// `scene.removeProjectKept`; other refusals in the window's alert.
    func removeProject(_ confirmation: RemoveProjectConfirmation, removeWorktrees: Bool) async {
        switch await RemoveProjectFlow.remove(confirmation, removeWorktrees: removeWorktrees, store: store) {
        case .removed(let kept):
            scene.projectsChanged(store.projects, sessions: store.sessions)
            if let kept { scene.removeProjectKept = kept }
        // Already gone (a second submit, or another client removed it): just drop what named it.
        case .gone: scene.projectsChanged(store.projects, sessions: store.sessions)
        case .askAgain(let again): scene.confirmingRemoveProject = again
        case .failed(let message): scene.errorMessage = message
        }
    }

    /// Closes a tab; the last tab of a shown bottom/side region collapses it (`TabClose`). A terminal is closed through
    /// `terminal.close` (its tab goes with it), so its region collapses in a second `layout.apply` after that answer;
    /// every other tab closes and collapses in one batch.
    func close(_ surface: Surface, in session: Session) async {
        // Planned on the store's current copy: another tab may have left the region since the view's copy.
        let layout = (store.session(session.id) ?? session).effectiveLayout
        do {
            if case .terminal(let id) = surface {
                let emptied = TabClose.emptiedRegion(removing: surface, from: layout)
                try await store.closeTerminal(id)
                if let emptied { _ = try await store.applyLayout(TabClose.emptying(emptied), to: session.id) }
            } else {
                let ops = TabClose.ops(closing: surface, in: layout)
                guard !ops.isEmpty else { return }
                _ = try await store.applyLayout(ops, to: session.id)
            }
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
        }
    }

    /// Moves a tab to `region` before `before` (nil: at the end) as one `layout.apply` batch (`TabMove.ops`: opens a
    /// collapsed target), then selects and focuses it there. Nothing to do (not open, no-op) sends nothing; a
    /// refusal (`notFound`: closed meanwhile) shows in the window's alert.
    /// Returns the session the daemon answered with (nil: nothing sent, or refused).
    @discardableResult
    func moveTab(_ surface: Surface, to region: LayoutRegion, before: Surface?, in session: Session) async -> Session? {
        let ops = TabMove.ops(moving: surface, to: region, before: before, in: session.effectiveLayout)
        guard !ops.isEmpty else { return nil }
        do {
            let updated = try await store.applyLayout(ops, to: session.id)
            scene.select(surface, in: updated)
            return updated
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
            return nil
        }
    }

    /// Carries out a drop's moves (`TabDropRouting.moves`), one batch each, in order. The first is planned against the
    /// drop's session (what the moves were routed on), each later one against the session after the move before (the
    /// daemon's answer, else the store's current one), never the drop's now stale copy.
    func perform(_ moves: [TabDropMove], in session: Session) async {
        var current = session
        for move in moves {
            let updated = await moveTab(move.surface, to: move.region, before: move.before, in: current)
            current = updated ?? store.session(session.id) ?? current
        }
    }

    /// True when the daemon restarted the terminal's shell.
    @discardableResult
    func restart(_ terminal: TerminalID) async -> Bool {
        do {
            _ = try await store.restartTerminal(terminal)
            return true
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
            return false
        }
    }

    @discardableResult
    private func apply(_ operation: LayoutOp, to session: Session, selecting surface: Surface?) async -> Session? {
        do {
            let updated = try await store.applyLayout(operation, to: session.id)
            if let surface { scene.select(surface, in: updated) }
            return updated
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
            return nil
        }
    }
}

/// Where a new browser tab opens. Pure, so it is tested.
enum BrowserOpening {
    /// Beside the focused browser tab (its region), else nil: the daemon's rule (`SessionLayout.openingRegion`: beside the
    /// session's browser tabs, else side).
    static func region(beside focused: Surface?, in layout: SessionLayout) -> LayoutRegion? {
        guard let focused, case .browser = focused else { return nil }
        return layout.region(of: focused)
    }
}
