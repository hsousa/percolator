import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// Turns a view's intent into daemon calls, selecting what it opened and reporting errors in the window's alert.
/// Nothing is applied locally: the layout only ever changes through the daemon's `session.upserted`.
@MainActor
struct WorkspaceActions {
    let store: DaemonStore
    let scene: SceneModel

    func openTerminal(in session: Session) async {
        do {
            let opened = try await store.openTerminal(session: session.id)
            // Before the panel can appear, so the terminal's first render already wants focus.
            scene.willOpenTerminal(opened.id, in: session)
            // The daemon adds the terminal's tab to the bottom region but does not un-collapse it: reveal the panel.
            let updated = try await store.applyLayout(.setCollapsed(.bottom, false), to: session.id)
            scene.didOpenTerminal(opened.id, in: updated)
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
        }
    }

    /// Moves the agent into a terminal tab. A running turn asks first (`scene.handoffConfirmation`); confirming calls
    /// this again with `interrupt`. Other refusals (`sessionBusy`, ...) end in the window's alert.
    func openAgentInTerminal(_ agent: AgentID, interrupt: Bool = false, in session: Session) async {
        do {
            let info = try await store.openAgentInTerminal(agent, interrupt: interrupt)
            scene.willOpenTerminal(info.id, in: session)
            // The daemon adds the terminal's tab to the bottom region but does not un-collapse it: reveal the panel.
            let updated = try await store.applyLayout(.setCollapsed(.bottom, false), to: session.id)
            scene.didOpenTerminal(info.id, in: updated)
        } catch let error as ProtocolError where error.code == .turnActive {
            scene.handoffConfirmation = agent
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
        }
    }

    func returnToRendered(_ agent: AgentID) async {
        do {
            _ = try await store.returnAgentToRendered(agent)
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
        }
    }

    /// Opens the Diff tab (side, #666) or focuses it where it is; `path` preselects that changed file in this window
    /// (Files' Open in Diff).
    func openDiff(in session: Session, selecting path: String? = nil) async {
        if let path { scene.diffSelections[session.id] = path }
        await openSingleton(.diff, in: session)
    }

    /// Opens the session's Files tab, or focuses it when it is open already.
    func openFiles(in session: Session) async {
        await openSingleton(.files, in: session)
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
    func openTasks(agent: AgentID, selecting key: String? = nil, in session: Session) async {
        // A provider without background tasks has no Tasks tab to open.
        let provider = session.agents.first { $0.id == agent }?.resolvedProvider
        guard TasksGating.isEnabled(provider: store.providerInfo(for: provider)) else { return }
        let surface = Surface.tasks(agent)
        var target = session
        let ops = TabOpening.ops(for: surface, in: session.effectiveLayout)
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

    /// Opens the project's Settings tab, or focuses it when it is open already. Only for the project's home (Home's
    /// Edit in Settings, the project header's Project Settings…): no other session has settings.
    func openSettings(in session: Session) async {
        await openSingleton(.settings, in: session)
    }

    /// Selects the project's home session and opens its Home tab, or focuses it when it is open already. Only for the
    /// home session: the daemon would accept `.home` on any session, so callers offer it on the home alone.
    func openHome(in home: Session) async {
        scene.selectedSessionID = home.id
        await openSingleton(.home, in: home)
    }

    /// Restores an archived session, expands its collapsed sidebar group and selects it. The refusal's text (nil on success) is for the caller to show inline (Home's
    /// history), never the window's alert; `worktreeMissing` leaves the session archived.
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
    private func openSingleton(_ surface: Surface, in session: Session) async {
        var target = session
        let ops = TabOpening.ops(for: surface, in: session.effectiveLayout)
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

    /// Archive (sidebar, unavailable-provider banner), without asking (#836): the daemon refuses `workRunning` while an
    /// agent works, a background task runs or a terminal runs a job, and only then `scene.confirmingArchive` asks.
    func requestArchive(_ session: Session) async {
        await archive(session, force: false, ifIdle: true)
    }

    /// Archives the session. Never asks for the worktree's removal (#749: a pool slot is released whatever, a legacy
    /// folder kept). `workRunning` asks through `scene.confirmingArchive`, whose Archive sends `stopWork` (stops the
    /// work, keeps refusing uncommitted changes). Uncommitted changes in a pool slot (`ArchiveRefusal`) ask through
    /// `scene.dirtyArchive`; `force` discards them and archives. One archive per session at a time (`scene.archiving`):
    /// a second click while one is in flight sends nothing.
    func archive(_ session: Session, force: Bool, ifIdle: Bool = false, stopWork: Bool = false) async {
        guard scene.archiving.insert(session.id).inserted else { return }
        defer { scene.archiving.remove(session.id) }
        do {
            _ = try await store.archiveSession(session.id, force: force, ifIdle: ifIdle, stopWork: stopWork)
            scene.didArchive(session.id, agents: session.agents.map(\.id))
        } catch {
            if (error as? ProtocolError)?.code == .workRunning {
                scene.confirmingArchive = session
            } else if let refusal = ArchiveRefusal(error, session: session) {
                scene.dirtyArchive = SceneModel.PendingArchive(session: session, refusal: refusal)
            } else {
                scene.errorMessage = ErrorMessage.text(for: error)
            }
        }
    }

    /// Removes the project (after `scene.confirmingRemoveProject` asked), forcing only the work the dialog named. Work
    /// that started after it opened (`sessionBusy`) asks again with fresh counts, or a sentence saying work started when
    /// the mirror shows none yet, and that dialog always forces (`afterBusy`); kept worktrees show in
    /// `scene.removeProjectKept`; other refusals in the window's alert.
    func removeProject(_ confirmation: RemoveProjectConfirmation, removeWorktrees: Bool) async {
        // Already gone (a second submit, or another client removed it): nothing to send, just drop what named it.
        guard store.projects.contains(where: { $0.id == confirmation.projectID }) else {
            scene.projectsChanged(store.projects, sessions: store.sessions)
            return
        }
        do {
            let removal = try await store.removeProject(
                confirmation.projectID, removeWorktrees: removeWorktrees, force: confirmation.force
            )
            scene.projectsChanged(store.projects, sessions: store.sessions)
            if !removal.keptWorktrees.isEmpty {
                scene.removeProjectKept = RemoveProjectKept(projectName: confirmation.projectName, worktrees: removal.keptWorktrees)
            }
        } catch let error as ProtocolError where error.code == .sessionBusy {
            guard let project = store.projects.first(where: { $0.id == confirmation.projectID }) else {
                scene.projectsChanged(store.projects, sessions: store.sessions)
                return
            }
            scene.confirmingRemoveProject = RemoveProjectConfirmation(project: project, sessions: store.sessions, afterBusy: true)
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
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
                if let emptied { _ = try await store.applyLayout(.setCollapsed(emptied, true), to: session.id) }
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
    /// collapsed target), then selects and focuses it there. Nothing to do (Home, not open, no-op) sends nothing; a
    /// refusal (`notFound`: closed meanwhile) shows in the window's alert.
    /// Returns the session the daemon answered with (nil: nothing sent, or refused).
    @discardableResult
    func moveTab(_ surface: Surface, to region: LayoutRegion, before: Surface?, in session: Session) async -> Session? {
        let pinned: Surface? = SettingsModel.isHome(session, in: store.projects) ? .home : nil
        let ops = TabMove.ops(moving: surface, to: region, before: before, in: session.effectiveLayout, pinned: pinned)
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
