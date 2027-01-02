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
    /// (Files' Open in Diff, the transcript's Open in Diff Tab), keeping the rest of the window's review.
    func openDiff(in session: Session, selecting path: String? = nil, region: LayoutRegion? = nil) async {
        if let path {
            scene.diffReviews[session.id, default: DiffReviewState(offersSession: store.workspaceProject(of: session.id) == nil)].openInDiff(path)
        }
        await openSingleton(.diff, in: session, region: region)
    }

    /// Opens the session's Files tab (in `region`, else its usual one), or focuses it when it is open already.
    func openFiles(in session: Session, region: LayoutRegion? = nil) async {
        await openSingleton(.files, in: session, region: region)
    }

    /// Shows `project` on its Settings tab (#1635), opening it; without a workspace (an older daemon), on its page's Settings.
    func showProjectSettings(_ project: ProjectID) {
        guard let workspace = store.workspace(of: project) else { return scene.showProjectPage(project, tab: .settings) }
        scene.selectedProjectID = project
        Task { await openSingleton(.settings, in: workspace) }
    }

    /// Shows the project's setup chat (#1383), started when none is open.
    func setUpProject(_ project: ProjectID) async {
        do {
            let host = scene.selectedHost
            let chat = try await store.setUpProject(project)
            // The person moved to another host meanwhile: the chat waits in its project.
            guard scene.selectedHost == host else { return }
            scene.selectedProjectID = project
            await openAgentTab(chat.agent, in: chat.workspace)
        } catch {
            scene.errorMessage = ErrorMessage.text(for: error)
        }
    }

    /// Hides the Overview's out-of-date card for that change, on every device (#1731).
    func dismissSetupChange(_ project: ProjectID, change: String) async {
        do { try await store.dismissSetupChange(project, change: change) } catch { scene.errorMessage = ErrorMessage.text(for: error) }
    }

    /// Hides the Overview's setup card on every device.
    func dismissProjectSetup(_ project: ProjectID) async {
        do { try await store.dismissProjectSetup(project) } catch { scene.errorMessage = ErrorMessage.text(for: error) }
    }

    /// Shows `project` on its Overview.
    func showProjectOverview(_ project: ProjectID) {
        scene.showProjectPage(project)
        if let workspace = store.workspace(of: project) { scene.select(.overview, in: workspace) }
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
    /// changes nothing (an agent has a tab while it is open).
    func revealAgent(_ agent: AgentID, in sessionID: SessionID) async {
        guard let session = store.session(sessionID) else { return }
        let surface = Surface.agent(agent)
        let layout = session.effectiveLayout
        guard let region = layout.region(of: surface) else { return }
        if !layout.isCollapsed(region), scene.selection(in: session)[region] == surface { return }
        await show(surface, in: session)
    }

    /// Shows and focuses `agent`'s tab for a transcript jump (#871): a closed agent comes back first (`agent.reopen`, ADR
    /// 0056), a missing tab opens, a collapsed region shows. An
    /// archived session's layout can't change: only a tab already on screen is selected, else the window says why.
    /// False: the tab couldn't be shown.
    @discardableResult
    func openAgentTab(_ agent: AgentID, in session: Session) async -> Bool {
        let surface = Surface.agent(agent)
        var session = store.session(session.id) ?? session
        if session.status != .archived, session.closedAgents?.contains(where: { $0.id == agent }) == true {
            do { session = try await store.reopenAgent(agent) } catch {
                scene.errorMessage = ErrorMessage.text(for: error)
                return false
            }
        }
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
        let queuedChildren = store.queuedChildren(of: session.id)
        do {
            _ = try await store.archiveSession(flow.request(queuedChildren: queuedChildren))
        } catch {
            ask(about: error, archiving: session, flow: flow, queuedChildren: queuedChildren)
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
    private func ask(about error: any Error, archiving session: Session, flow: ArchiveFlow, queuedChildren: [ArchiveChild]) {
        if let prompt = flow.queuedPrompt(
            for: error, sessionName: session.name, landing: store.queuedLanding(of: session.id), queuedChildren: queuedChildren) {
            scene.queuedArchive = SceneModel.QueuedArchive(session: session, flow: flow, prompt: prompt)
            return
        }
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

    /// The person's answer about archiving a session with work in the merge queue (#1592).
    func answer(_ choice: QueuedArchivePrompt.Choice, _ pending: SceneModel.QueuedArchive) async {
        switch choice {
        case .cancel: return
        case .whenLanded:
            do { try await store.setArchiveWhenLanded(pending.id, true) } catch { scene.errorMessage = ErrorMessage.text(for: error) }
        case .removeAndArchive: await answer(.removeFromQueue(children: pending.prompt.children.map(\.sessionID)), session: pending.session, flow: pending.flow)
        }
    }

    /// The merge queue's own requests (its line, the project page): a refusal shows in the window's alert.
    @discardableResult
    func mergeQueue(_ request: @escaping @MainActor (DaemonStore) async throws -> Void) -> Task<Void, Never> {
        Task { [store, scene] in
            do { try await request(store) } catch { scene.errorMessage = ErrorMessage.text(for: error) }
        }
    }

    /// Takes one landing out of the queue; one that left meanwhile is no error.
    func removeFromMergeQueue(_ landing: SessionLanding) {
        mergeQueue { try await $0.removeFromMergeQueue(landing) }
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

    /// The person closes a tab (⌘W, its close button, middle click, its menu): at once, or asks first (the window's
    /// alert) when it is a working agent's.
    func requestClose(_ surface: Surface, in session: Session) {
        if let confirmation = TabCloseConfirmation(closing: surface, in: session) {
            scene.closeConfirmation = confirmation
        } else {
            Task { await close(surface, in: session) }
        }
    }

    /// Closes a tab; the last tab of a shown bottom/side region collapses it (`TabClose`). A terminal is closed through
    /// `terminal.close` (its tab goes with it), so its region collapses in a second `layout.apply` after that answer;
    /// an agent's the same through `agent.close` (ADR 0056: the agent closes with its tabs; one the daemon says works asks,
    /// `stoppingWork` is that answer); every other tab closes and collapses in one batch. A shown tab hands over to its
    /// neighbour first (#1535), so the next ⌘W closes that one; a closed tab is kept for Reopen Closed Tab.
    func close(_ surface: Surface, stoppingWork: Bool = false, in session: Session) async {
        guard scene.closingTabs[session.id, default: []].insert(surface).inserted else { return }
        // An agent's Tasks tab goes with it.
        let leaving: Set<Surface> = if case .agent(let id) = surface { [surface, .tasks(id)] } else { [surface] }
        let closing = (scene.closingTabs[session.id] ?? []).union(leaving)
        // Planned on the store's current copy: another tab may have left the region since the view's copy.
        let session = store.session(session.id) ?? session
        // Without the tabs already on their way out, or closing a region's last two would leave it open and empty.
        var layout = session.effectiveLayout
        for region in LayoutRegion.allCases {
            layout.setSurfaces(layout.surfaces(in: region).filter { leaving.contains($0) || !closing.contains($0) }, in: region)
        }
        let closed = ClosedTab(closing: surface, in: session)
        let handedOver = handOver(surface, closing: closing, in: session)
        do {
            if case .agent(let id) = surface {
                let emptying = TabClose.emptying(removing: leaving, from: layout)
                try await store.closeAgent(id, force: stoppingWork)
                if let closed { scene.closedTabs.add(closed, in: session.id) }
                if !emptying.isEmpty { _ = try await store.applyLayout(emptying, to: session.id) }
            } else if case .terminal(let id) = surface {
                let emptied = TabClose.emptiedRegion(removing: surface, from: layout)
                try await store.closeTerminal(id)
                if let closed { scene.closedTabs.add(closed, in: session.id) }
                if let emptied { _ = try await store.applyLayout(TabClose.emptying(emptied), to: session.id) }
            } else {
                let ops = TabClose.ops(closing: surface, in: layout)
                guard !ops.isEmpty else { return scene.didClose(surface, in: session.id) }
                _ = try await store.applyLayout(ops, to: session.id)
                if let closed { scene.closedTabs.add(closed, in: session.id) }
            }
            scene.finishClosing(surface, in: session.id, store: store)
        } catch {
            scene.didClose(surface, in: session.id)
            // Still open: shown again, unless the person went on to another tab.
            if let handedOver, let current = store.session(session.id), scene.selection(in: current)[handedOver.region] == handedOver.to {
                if handedOver.hadFocus { scene.select(surface, in: current) } else { scene.state.select(surface, in: current) }
            }
            if case .agent(let id) = surface, (error as? ProtocolError)?.code == .workRunning {
                scene.closeConfirmation = TabCloseConfirmation(stopping: id, in: store.session(session.id) ?? session)
            } else {
                scene.errorMessage = ErrorMessage.text(for: error)
            }
        }
    }

    /// Shows the neighbour of `surface` when `surface` is its region's shown tab, with the focus if it had it. Nil: not
    /// shown, or no tab left there.
    private func handOver(_ surface: Surface, closing: Set<Surface>, in session: Session) -> (region: LayoutRegion, to: Surface, hadFocus: Bool)? {
        let layout = session.effectiveLayout
        guard let region = layout.region(of: surface), scene.selection(in: session)[region] == surface,
              let next = TabClose.neighbour(of: surface, in: layout, closing: closing) else { return nil }
        let hadFocus = scene.focusedSurface(in: session) == surface
        if hadFocus { scene.select(next, in: session) } else { scene.state.select(next, in: session) }
        return (region, next, hadFocus)
    }

    /// Reopen Closed Tab (#1535): the last tab this window closed in `session` that can come back, at its place (its region
    /// shown), selected and focused. A refusal shows in the window's alert and forgets the tab; a lost connection keeps it,
    /// unless its record was made already (a second try would make another terminal).
    func reopenClosedTab(in session: Session) async {
        let session = store.session(session.id) ?? session
        guard let closed = scene.closedTabs.takeLast(in: session, closing: scene.closingTabs[session.id] ?? []) else { return }
        let wasOpen = Set(LayoutRegion.allCases.flatMap(session.effectiveLayout.surfaces)).subtracting(scene.closingTabs[session.id] ?? [])
        // Opened by its layout op alone; an agent comes back first (`agent.reopen`).
        let isSurface = switch closed.content {
        case .surface(.agent): false
        case .surface: true
        default: false
        }
        var isMade = false
        let reveal: [LayoutOp] = closed.region == .main ? [] : [.setCollapsed(closed.region, false)]
        do {
            let surface = try await open(closed, in: session)
            isMade = !isSurface
            // The daemon answered with a tab already open (another anchor of the same local page): shown, never moved.
            if wasOpen.contains(surface) { return await show(surface, in: store.session(session.id) ?? session) }
            scene.didClose(surface, in: session.id)
            // Its record may precede the session's event.
            scene.willOpen(surface, in: closed.region, session: session.id)
            let place: LayoutOp = isSurface
                ? .openTab(surface, in: closed.region, at: closed.index) : .moveTab(surface, to: closed.region, at: closed.index)
            let updated = try await store.applyLayout([place] + reveal, to: session.id)
            scene.select(surface, in: updated)
        } catch {
            if !(error is ProtocolError), !isMade { scene.closedTabs.add(closed, in: session.id) }
            scene.errorMessage = ErrorMessage.text(for: error)
        }
    }

    /// The tab `closed` opens as: a record the daemon makes again, or the surface itself (opened by its layout op).
    private func open(_ closed: ClosedTab, in session: Session) async throws -> Surface {
        switch closed.content {
        case .surface(.agent(let id)):
            try await store.reopenAgent(id)
            return .agent(id)
        case .surface(let surface): return surface
        case .browser(let url): return .browser(try await store.openBrowser(session: session.id, url: url, region: closed.region))
        case .preview(let path): return .preview(try await store.openPreviewTab(session: session.id, path: path, region: closed.region).id)
        case .simulator(let udid): return .simulator(try await store.openSimulatorTab(session: session.id, udid: udid, region: closed.region))
        case .terminal(let preset): return .terminal(try await store.openTerminal(session: session.id, preset: preset).id)
        case .panel(let name, let props, let state, let tables):
            let tab = try await store.openPanel(session: session.id, panel: name, props: props, region: closed.region)
            // The panel is back without its toolbar's values and its tables' columns at worst.
            if let state, !state.isEmpty { try? await store.setPanelState(session: session.id, tab: tab.id, state: state) }
            for (table, columns) in tables ?? [:] {
                try? await store.setPanelColumns(session: session.id, tab: tab.id, table: table, columns: columns)
            }
            return .panel(tab.id)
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
