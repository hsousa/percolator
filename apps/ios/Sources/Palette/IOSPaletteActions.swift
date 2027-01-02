import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UIKit

/// What the palette's rows and commands act on in one scene (#1082): the shell's selection, view memory and sheets.
/// Built by `ShellView` each time a palette opens; its bindings write the shell's `@State`.
@MainActor struct PaletteShell {
    let hosts: HostsStore
    /// The host's scope (its warm agent sessions: what Fork Session… forks from); nil while it has none.
    let scope: @MainActor (HostRef) -> HostScope?
    @Binding var scene: ClientSceneState
    let memory: SceneViewMemory
    /// Shows a space of the shown host's store, as its chip does (#1582).
    let showSpace: @MainActor (SpaceID, DaemonStore) -> Void
    /// Read when an action runs: the palette stays up across a size-class switch.
    let width: SceneWidth
    /// Opens the Settings sheet on a section (`IOSSettingsSection` id; nil = the top).
    let openSettings: @MainActor (String?) -> Void
    /// Opens the Settings sheet on a host's or project's page (#1099).
    let openSettingsPage: @MainActor (IOSSettingsRoute) -> Void
    let pair: @MainActor () -> Void
    /// A palette that starts on `page` (one up closes first): a row menu's Rename…, Fork from Here (#1084).
    let openPalette: @MainActor (PalettePage) -> Void
    /// Closes the palette that is up (an added project shows, #1084).
    let closePalette: @MainActor () -> Void
    /// A refusal outside the workspace (archive, host defaults): the shell's alert.
    let showError: @MainActor (String) -> Void
    let isUITesting: Bool
    /// The scene's New Session drafts, one per host (#1083).
    let newSessionDrafts: NewSessionDrafts
    /// The scene's New Agent drafts, one per session (#1454).
    let newAgentDrafts: NewAgentDrafts
    /// The scene's New Session drafts on issues (#1617).
    let workItemDrafts: WorkItemDrafts
    /// The scene's composer drafts (#1076).
    let drafts: ComposerDrafts
    /// The palette up now, if any (New Session closes it after a create only while it still shows that draft).
    let currentPalette: @MainActor () -> PaletteModel?
    /// The scene's Archive and Remove Project questions (#439).
    let prompts: SessionControlPrompts
    /// Shows a question: at once, or once the palette's sheet is gone (two can't show at once).
    let presentPrompt: @MainActor (@escaping @MainActor () -> Void) -> Void

    func connection(_ host: HostRef) -> HostConnection? { hosts.hosts.first { $0.ref == host } }

    /// Each host's icon cache, for the project tiles on palette rows (#1458); set on every palette the shell opens.
    var projectIconCaches: PaletteProjectIcons {
        PaletteProjectIcons { [scope] host in scope(host)?.projectIcons }
    }

    /// The host the scene shows (`HostButtonModel.shownHost`, the one rule).
    var shownHost: HostConnection? { HostButtonModel.shownHost(in: hosts, selected: scene.selectedHost ?? .local) }

    /// Shows `host` (switching to it) without changing the selection on it.
    func showHost(_ host: HostRef) {
        let before = scene.selectedHost
        scene.selectHost(host)
        if scene.selectedHost != before { memory.show(host: host) }
    }

    /// Shows `host` (switching to it), then `session` there; nil when the host or session is gone.
    @discardableResult func show(_ session: SessionID, on host: HostRef) -> (HostConnection, Session)? {
        guard let connection = connection(host), let target = connection.store.session(session) else { return nil }
        scene.selectHost(host)
        // Now, not in the shell's `onChange`: the workspace state an action writes next must be the new host's.
        memory.show(host: host)
        if scene.sessionIDOnScreen(in: connection.store) != session { SessionSwitchProbe.shared.begin() }
        scene.show(session, in: connection.store)
        return (connection, target)
    }

    /// Shows `project` of the shown host on its Overview.
    func showOverview(of project: ProjectID, on host: HostRef) {
        scene.selectedProject = project
        guard let connection = connection(host), let session = connection.store.workspace(of: project) else { return }
        workspace(session, on: connection).show(.overview)
    }

    /// The workspace actions on `session` (its tab errors show in the workspace's alert).
    func workspace(_ session: Session, on connection: HostConnection) -> WorkspaceActions {
        let state = Bindable(memory.workspace(for: session.id))
        return WorkspaceActions(
            store: connection.store, session: session, width: width.value, scene: $scene,
            lastSecondary: state.lastSecondary, errorMessage: state.errorMessage, confirmingClose: state.confirmingClose)
    }

    /// Opens (or shows, when open) a Diff, Files or terminal tab in `session` after showing it.
    func openTab(_ kind: NewTabKind, in session: SessionID, on host: HostRef) {
        guard let (connection, target) = show(session, on: host) else { return }
        let actions = workspace(target, on: connection)
        let layout = target.effectiveLayout
        Task {
            if let surface = kind.surface, layout.region(of: surface) != nil {
                actions.show(surface)
            } else {
                await actions.open(kind)
            }
        }
    }

    /// Open… (#1428): a `kind` tab in `session` in `region` (nil: its usual place) after showing it.
    func open(_ kind: NewTabKind, region: LayoutRegion?, in session: SessionID, on host: HostRef) {
        guard let (connection, target) = show(session, on: host) else { return }
        let actions = workspace(target, on: connection)
        Task { await actions.open(kind, region: region) }
    }

    /// Open… (#1428): a tab of `panel` in `session` after showing it; the refusal's text, or nil.
    func openPanel(_ panel: String, props: [String: JSONValue]?, region: LayoutRegion?, in session: SessionID, on host: HostRef) async -> String? {
        guard let (connection, target) = show(session, on: host) else { return nil }
        return await workspace(target, on: connection).openPanel(panel, props: props, region: region)
    }

    /// Opens `path`'s preview tab in `session` after showing it (#1173: a palette Files row).
    func openPreview(_ path: String, in session: SessionID, on host: HostRef) {
        guard let (connection, target) = show(session, on: host) else { return }
        let actions = workspace(target, on: connection)
        Task { await actions.openPreview(path: path) }
    }

    /// Shows `session` with its simulator tab on `udid` (the build queue's Show in Session).
    func openSimulator(_ udid: String, in session: SessionID, on host: HostRef) {
        guard let (connection, target) = show(session, on: host) else { return }
        let actions = workspace(target, on: connection)
        Task { await actions.openSimulator(udid: udid) }
    }

    /// Opens (or shows, when open) `agent`'s Tasks tab in `session` after showing it (#926: Show Tasks).
    func openTasks(agent: AgentID, in session: SessionID, on host: HostRef) {
        guard let (connection, target) = show(session, on: host) else { return }
        let actions = workspace(target, on: connection)
        let model = memory.tasks(for: agent)
        Task { await actions.openTasks(agent: agent, model: model) }
    }
}

/// The scene's widths (#1263: the window's from the shell, the workspace's from `SessionWorkspace`), read by palette
/// actions when they run and by the workspace's split.
@MainActor @Observable final class SceneWidth {
    var window = 0.0
    var workspace = 0.0
    /// Where the nav bar's content must stop, in window points (`BarRegionReader`; 0 = not known): an open Duo's status
    /// bar sits at the bar's top trailing corner.
    var barMaxX = 0.0

    var value: WorkspaceWidth { WorkspaceWidth(window: window, workspace: workspace) }
}

/// The built-in plugins' reads (#1082) from this device's host stores.
@MainActor final class IOSPaletteSource: PaletteSource {
    private let hosts: HostsStore
    private let scope: @MainActor (HostRef) -> HostScope?
    /// The space the scene shows on a host; nil for a host it doesn't show.
    private let shownSpace: @MainActor (HostRef, SidebarLayout) -> SpaceID?

    init(
        hosts: HostsStore, scope: @escaping @MainActor (HostRef) -> HostScope?,
        shownSpace: @escaping @MainActor (HostRef, SidebarLayout) -> SpaceID?
    ) {
        self.hosts = hosts
        self.scope = scope
        self.shownSpace = shownSpace
    }

    private func store(_ host: HostRef) -> DaemonStore? { hosts.hosts.first { $0.ref == host }?.store }

    func sessions(on host: HostRef) -> [Session] { store(host)?.sidebarSessions ?? [] }
    func projects(on host: HostRef) -> [Project] { store(host)?.projects ?? [] }

    func spaces(on host: HostRef) -> PaletteSpaces? {
        guard let store = store(host), store.supportsSpaces else { return nil }
        return PaletteSpaces(layout: store.sidebar, shown: shownSpace(host, store.sidebar))
    }

    /// The live commands are a warm conversation's (one the scene showed).
    func agent(_ agent: AgentID, in session: Session, on host: HostRef) -> PaletteAgent? {
        guard let store = store(host) else { return nil }
        return PaletteAgent(
            agentID: agent, session: session, store: store,
            liveCommands: scope(host)?.agentSessions.existing(agent)?.slashCommands ?? [])
    }

    func agentDefaults(on host: HostRef) -> [PaletteAgentDefaults] {
        guard let store = store(host), case .connected = store.connection else { return [] }
        return store.providers.filter { HostSettingKey.agentDefaultProviders.contains($0.id) }.map { info in
            PaletteAgentDefaults(
                provider: info.id, info: store.settingsProvider(for: info.id), catalog: store.modelCatalog(for: info.id),
                current: store.hostSettings?.agentDefaults?[info.id] ?? AgentSettings())
        }
    }

    func searchFiles(_ query: String, in session: SessionID, on host: HostRef) async -> [String]? {
        guard let client = store(host)?.client else { return nil }
        return try? await client.searchFiles(session: session, query: query).paths
    }

    func searchHistory(_ params: HistorySearchParams, on host: HostRef) async -> [HistorySearchHit]? {
        guard let client = store(host)?.client else { return nil }
        return try? await client.searchHistory(params).hits
    }

    /// The New Tab menu's kinds (no Background Tasks on iOS's New Tab).
    func openKinds(in session: SessionID, on host: HostRef) -> [PaletteOpenKind] {
        PaletteOpenKind.allCases.filter { $0.newTabKind != nil }
    }

    /// A refused or failed list shows no panels.
    func panels(in session: SessionID, on host: HostRef) async -> [PanelInfo]? {
        try? await store(host)?.listPanels(session: session)
    }
}

/// What the built-in plugins' rows do on iOS (#1082). New Window only where the device has more than one scene
/// (iPad); no Finder. New Session (#1083), Rename, Fork and Add Project (#1084) push their pages, as on the Mac.
@MainActor final class IOSPaletteActions: PaletteActions {
    private let shell: PaletteShell

    init(shell: PaletteShell) {
        self.shell = shell
    }

    var capabilities: PaletteCapabilities { IOSPaletteActions.capabilities(multipleScenes: UIApplication.shared.supportsMultipleScenes) }

    /// iPad windows are scenes; an iPhone has one. No Finder.
    nonisolated static func capabilities(multipleScenes: Bool) -> PaletteCapabilities {
        let pages: PaletteCapabilities = [.newSession, .renameSession, .addProject, .agents]
        return multipleScenes ? pages.union(.newWindow) : pages
    }

    func open(session: SessionID, on host: HostRef, newWindow: Bool) {
        if newWindow {
            NewSceneRequest.open(HostSession(host: host, session: session))
        } else {
            shell.show(session, on: host)
        }
    }

    func newTerminal(in session: SessionID, on host: HostRef) { shell.openTab(.terminal, in: session, on: host) }

    /// Pushed in this palette (#1083), never a second palette.
    func newSession(in project: ProjectID, on host: HostRef) -> PalettePage? {
        IOSNewSession.page(shell: shell, requested: project, on: host)
    }

    /// New Agent's page (#1454), pushed in this palette like New Session's.
    func newAgent(in session: SessionID, region: LayoutRegion?, on host: HostRef) -> PalettePage? {
        IOSNewSession.agentPage(shell: shell, in: session, region: region, on: host)
    }

    /// Rename Agent's page (#1454); nil when the agent is closed.
    func renameAgent(_ agent: AgentID, in session: SessionID, on host: HostRef) -> PalettePage? {
        guard let store = shell.connection(host)?.store, let target = store.session(session) else { return nil }
        let provider = store.providerInfo(for: target.agents.first { $0.id == agent }?.resolvedProvider)
        return RenameAgentPage.make(agent: agent, in: target, providerName: ProviderDisplay.name(for: provider)) { name in
            try await store.renameAgent(agent, name: name)
        }
    }

    /// Rename Session's page (#1084); nil for a session that can't be renamed (archived, workspace missing).
    func renameSession(_ session: SessionID, on host: HostRef) -> PalettePage? {
        guard let store = shell.connection(host)?.store, let target = store.session(session), RenameSessionModel.canRename(target)
        else { return nil }
        shell.showHost(host)
        return RenameSessionPage.make(session: target) { params in
            try await store.renameSession(params.sessionID, name: params.name, branch: params.branch)
        }
    }

    /// The latest forkable reply of the session's focused (else default) agent, from its warm conversation (one the scene
    /// showed); nil when the provider can't fork, no reply ended a turn yet or it is a project's workspace.
    private func forkRequest(for session: Session, on host: HostRef) -> ForkRequest? {
        guard !session.isProjectWorkspace, let scope = shell.scope(host), let agent = ForkPoint.agent(of: session, focus: shell.scene.focus(in: session)),
              let loaded = scope.agentSessions.existing(agent.id) else { return nil }
        return ForkPoint.request(
            session: session, agent: agent, conversation: loaded.conversation, provider: scope.store.providerInfo(for: agent.resolvedProvider))
    }

    func canFork(_ session: Session, on host: HostRef) -> Bool { forkRequest(for: session, on: host) != nil }

    /// The sessions-list row menu's Fork… (#1084): the cheap check (`ForkPoint.mayFork` on the warm agent), read in the
    /// row's body; the fork point is found when picked (`forkFromMenu`).
    func mayFork(_ session: Session, on host: HostRef) -> Bool {
        guard !session.isProjectWorkspace, let scope = shell.scope(host), let agent = ForkPoint.agent(of: session, focus: shell.scene.focus(in: session)),
              scope.agentSessions.existing(agent.id) != nil else { return false }
        return ForkPoint.mayFork(agent, provider: scope.store.providerInfo(for: agent.resolvedProvider))
    }

    /// Fork… from the row menu: the page, or the reason there is none yet (no turn has ended in a reply).
    func forkFromMenu(_ session: SessionID, on host: HostRef) -> PalettePage? {
        if let page = forkSession(session, on: host) { return page }
        shell.showError(String(localized: "There’s no finished reply to fork from yet."))
        return nil
    }

    func forkSession(_ session: SessionID, on host: HostRef) -> PalettePage? {
        guard let target = shell.connection(host)?.store.session(session), let request = forkRequest(for: target, on: host) else { return nil }
        return forkPage(for: request, on: host)
    }

    /// Fork Session's page at `request`'s reply (#1084): the fork is shown once made, while the scene still shows its host
    /// (#267). Nil when the session or host is gone.
    func forkPage(for request: ForkRequest, on host: HostRef) -> PalettePage? {
        guard let store = shell.connection(host)?.store, store.session(request.sessionID) != nil else { return nil }
        shell.showHost(host)
        let isGit = store.projects.first { $0.id == request.projectID }?.isGitRepository ?? false
        let shell = shell
        return ForkSessionPage.make(
            request: request, isGitRepository: isGit,
            backend: ForkSessionPage.Backend(
                previewBranch: { [weak store] project, name in
                    try? await store?.previewWorkspace(projectID: project, name: name, workspace: .newWorktree(branch: nil, baseRef: nil)).branch
                },
                branches: { [weak store] project in
                    guard let list = try? await store?.projectBranches(project) else { return nil }
                    return Set(list.branches.map(\.name))
                },
                fork: { [weak store] params in
                    guard let store else { return }
                    let created = try await store.forkSession(params)
                    guard shell.shownHost?.ref == host else { return }
                    shell.show(created.session.id, on: host)
                }))
    }

    /// Add Project's page (#1084, the add half of #508): what it adds (or shows) is selected and the palette closes; from
    /// a group header's menu (#509) it joins that group (opened). Nil while the host isn't connected (nothing to browse).
    func addProject(on host: HostRef) -> PalettePage? { addProject(on: host, group: nil) }

    /// `clone`: the address Clone is filled in with (#1726).
    func addProject(on host: HostRef, group: GroupID?, clone: String? = nil) -> PalettePage? {
        guard let connection = shell.connection(host), case .connected = connection.store.connection else { return nil }
        shell.showHost(host)
        let store = connection.store, shell = shell
        // The group's space, else the one the scene shows (#1582), until the person picks another (#1725).
        let placement = ProjectPlacement(store: store) { shell.scene.spaceForNewProject(in: group, layout: store.sidebar) }
        let join: @MainActor (Project, SpaceID?) -> Void = { project, space in
            guard let group = ClientSceneState.groupForNewProject(group, space: space, layout: store.sidebar) else { return }
            let ops = MoveToGroupMenu.opsAdding(project.id, to: group, in: store.sidebar)
            guard !ops.isEmpty else { return }
            if shell.shownHost?.ref == host { shell.scene.setGroup(group, collapsed: false) }
            Task {
                do { _ = try await store.applySidebar(ops) } catch { shell.showError(ErrorMessage.text(for: error)) }
            }
        }
        let draft = AddProjectDraft(
            store: store, hostName: connection.name, isLocal: false, placement: placement, address: clone,
            isShown: { shell.currentPalette()?.addProject === $0 },
            added: { project, space in
                if shell.shownHost?.ref == host { shell.scene.selectedProject = project.id }
                shell.closePalette()
                join(project, space)
            },
            // The person went on: what they look at stays.
            clonedUnseen: join, failedUnseen: { shell.showError($0) })
        return AddProjectPage.make(draft)
    }

    func showSpace(_ space: SpaceID, on host: HostRef) {
        guard let store = shell.connection(host)?.store else { return }
        shell.showHost(host)
        shell.showSpace(space, store)
    }

    /// Worked out from the layout as it is now; the scene keeps its host.
    func moveProject(_ project: ProjectID, to space: SpaceID, on host: HostRef) {
        guard let store = shell.connection(host)?.store else { return }
        let ops = MoveToSpaceMenu.ops(moving: .project(project), to: space, in: store.sidebar)
        guard !ops.isEmpty else { return }
        Task { [shell] in
            do { _ = try await store.applySidebar(ops) } catch { shell.showError(ErrorMessage.text(for: error)) }
        }
    }

    /// The project's settings page (#1099), on its host's page in Settings.
    func openProjectSettings(of project: ProjectID, on host: HostRef) {
        shell.openSettingsPage(.project(host, project))
    }

    func canSetUp(_ project: Project, on host: HostRef) -> Bool { shell.connection(host)?.store.canSetUp(project) ?? false }

    /// The project's setup chat (#1383), started when none is open; shown while the scene still shows its host.
    func setUp(_ project: ProjectID, on host: HostRef) {
        guard let store = shell.connection(host)?.store else { return }
        shell.showHost(host)
        let shell = shell
        Task {
            do {
                let chat = try await store.setUpProject(project)
                guard shell.shownHost?.ref == host else { return }
                shell.scene.selectedProject = project
                guard let connection = shell.connection(host) else { return }
                await shell.workspace(chat.workspace, on: connection).openAgentTab(chat.agent)
            } catch {
                shell.showError(ErrorMessage.text(for: error))
            }
        }
    }

    /// Archive without asking (#836); only unfinished children (#1270), work still running or changes that would be lost
    /// ask (#439, as on the Mac): `ArchiveFlow`.
    func archive(session: SessionID, on host: HostRef) {
        guard let target = shell.connection(host)?.store.session(session), !shell.prompts.asks(about: session) else { return }
        archive(target, flow: ArchiveFlow(sessionID: target.id), on: host)
    }

    /// Sends `flow`'s request; a refusal it asks about sets the scene's question (carrying `flow`, so the answer adds to
    /// it), any other shows in the alert. One archive per session at a time.
    func archive(_ session: Session, flow: ArchiveFlow, on host: HostRef) {
        guard let store = shell.connection(host)?.store, shell.prompts.archiving.insert(session.id).inserted else { return }
        let shell = shell
        let queuedChildren = store.queuedChildren(of: session.id)
        Task {
            do {
                _ = try await store.archiveSession(flow.request(queuedChildren: queuedChildren))
                shell.prompts.archiving.remove(session.id)
            } catch {
                shell.prompts.archiving.remove(session.id)
                if let prompt = flow.queuedPrompt(
                    for: error, sessionName: session.name, landing: store.queuedLanding(of: session.id), queuedChildren: queuedChildren) {
                    shell.presentPrompt { shell.prompts.ask(prompt, about: session, on: host, flow: flow) }
                } else if let question = ArchiveFlow.question(for: error, sessionName: session.name) {
                    shell.presentPrompt { shell.prompts.ask(question, about: session, on: host, flow: flow, error: error) }
                } else {
                    shell.showError(ErrorMessage.text(for: error))
                }
            }
        }
    }

    /// The person's answer about archiving a session with work in the merge queue (#1593).
    func answer(_ choice: QueuedArchivePrompt.Choice, _ request: SessionControlPrompts.Archive) {
        switch choice {
        case .cancel: return
        case .removeAndArchive:
            let children = request.queuedPrompt?.children.map(\.sessionID) ?? []
            archive(request.session, flow: request.answered(.removeFromQueue(children: children)), on: request.host)
        case .whenLanded:
            guard let store = shell.connection(request.host)?.store else { return }
            let shell = shell
            Task {
                do { try await store.setArchiveWhenLanded(request.session.id, true) } catch { shell.showError(ErrorMessage.text(for: error)) }
            }
        }
    }

    /// Only turns stop (#439): never asked; a refusal shows in the alert.
    func stopSession(_ session: SessionID, on host: HostRef) {
        guard let store = shell.connection(host)?.store else { return }
        let shell = shell
        Task {
            do { try await store.stopSession(session) } catch { shell.showError(ErrorMessage.text(for: error)) }
        }
    }

    /// Remove Project… (#439): the scene's confirmation, with the store's counts now.
    func removeProject(_ project: ProjectID, on host: HostRef) {
        guard let store = shell.connection(host)?.store, let target = store.projects.first(where: { $0.id == project }) else { return }
        let request = SessionControlPrompts.RemoveProject(
            confirmation: RemoveProjectConfirmation(
                project: target, sessions: store.sessions, queue: store.mergeQueue(of: target.id)), host: host)
        let prompts = shell.prompts
        shell.presentPrompt { prompts.removeProject = request }
    }

    /// The confirmed removal: work that started meanwhile asks again (`afterBusy`), kept worktrees show in their alert.
    /// The project's selection and collapse state drop with it (`ShellView.reconcileLive`).
    func confirmRemoveProject(_ request: SessionControlPrompts.RemoveProject, removeWorktrees: Bool) {
        guard let store = shell.connection(request.host)?.store else { return }
        let shell = shell
        Task {
            switch await RemoveProjectFlow.remove(request.confirmation, removeWorktrees: removeWorktrees, store: store) {
            case .removed(let kept): shell.prompts.kept = kept
            case .gone: break
            case .askAgain(let again): shell.prompts.removeProject = SessionControlPrompts.RemoveProject(confirmation: again, host: request.host)
            case .failed(let message): shell.showError(message)
            }
        }
    }

    func canRunSetup(_ session: Session, on host: HostRef) -> Bool {
        shell.connection(host)?.store.canRunSetup(session) ?? false
    }

    /// Run Setup Again (#1374): the new Setup terminal reveals itself; a refusal shows in the alert.
    func runSetup(session: SessionID, on host: HostRef) {
        guard let store = shell.connection(host)?.store else { return }
        let shell = shell
        Task {
            do { try await store.runSetup(session) } catch { shell.showError(ErrorMessage.text(for: error)) }
        }
    }

    func revokeSpawnPlan(session: SessionID, on host: HostRef) {
        guard let store = shell.connection(host)?.store else { return }
        let shell = shell
        Task {
            do { try await store.revokeSpawnPlan(sessionID: session) } catch { shell.showError(ErrorMessage.text(for: error)) }
        }
    }

    /// On the scene's own session only (#1318); a refusal shows in the agent surface's toast.
    func run(_ command: PaletteAgentCommand, agent: AgentID, on host: HostRef) {
        guard let store = shell.connection(host)?.store else { return }
        shell.memory.surfaces.state(for: agent).run(command, agent: agent, store: store)
    }

    func copy(_ text: String) { UIPasteboard.general.string = text }

    /// Never offered (`capabilities`).
    func revealInFinder(_ path: String) {}

    func openSettings(pane: String) { shell.openSettings(pane) }
    func openHostSettings(_ host: HostRef) { shell.openSettingsPage(.host(host)) }

    func setAgentDefault(_ field: HostSettingKey.AgentDefaultField, _ value: String?, provider: ProviderID, on host: HostRef) {
        guard let store = shell.connection(host)?.store else { return }
        let shell = shell
        Task {
            do {
                try await store.setHostSetting(HostSettingKey.agentDefault(provider, field), value.map { .string($0) } ?? .unset)
            } catch {
                shell.showError(ErrorMessage.text(for: error))
            }
        }
    }

    /// Files rows open the file's preview tab (#1173); Reveal opens the Files tab (a placeholder until its iOS twin, #442).
    func openFile(_ path: String, in session: SessionID, on host: HostRef, reveal: Bool) {
        guard !reveal else { return shell.openTab(.files, in: session, on: host) }
        shell.openPreview(path, in: session, on: host)
    }

    /// Open… (#1428). Never Background Tasks (`openKinds`).
    func open(_ kind: PaletteOpenKind, region: LayoutRegion?, in session: SessionID, on host: HostRef) {
        guard let tab = kind.newTabKind else { return }
        shell.open(tab, region: region, in: session, on: host)
    }

    func openPanel(_ panel: String, props: [String: JSONValue]?, region: LayoutRegion?, in session: SessionID, on host: HostRef) async -> String? {
        await shell.openPanel(panel, props: props, region: region, in: session, on: host)
    }

    func showError(_ message: String) { shell.showError(message) }

    /// Shows the session and the agent's tab (archived: only one that shows), then jumps to the message (#1085). The
    /// jump is asked only of a tab that shows, so a refused open leaves nothing to jump to later.
    func openTranscript(_ target: TranscriptTarget, agent: AgentID, in session: SessionID, on host: HostRef) {
        guard let (connection, found) = shell.show(session, on: host) else { return }
        let actions = shell.workspace(found, on: connection)
        let memory = shell.memory
        Task {
            if await actions.openAgentTab(agent) { memory.surfaces.state(for: agent).show(target) }
        }
    }
}

/// The Settings sheet's sections the palette's Settings rows open (`SettingsSheet`).
enum IOSSettingsSection: String, CaseIterable {
    case hosts, notifications, about

    var pane: PaletteSettingsPane {
        switch self {
        case .hosts: PaletteSettingsPane(id: rawValue, title: String(localized: "Hosts"), symbol: "server.rack", keywords: ["remote", "pair"])
        case .notifications: PaletteSettingsPane(id: rawValue, title: String(localized: "Notifications"), symbol: "bell", keywords: ["alerts", "banners", "permission", "push", "mute"])
        case .about: PaletteSettingsPane(id: rawValue, title: String(localized: "About"), symbol: "info.circle", keywords: ["version", "build"])
        }
    }
}

/// iPad New Window (#1082): a new scene showing a session, through `NSUserActivity` (`ShellView` continues it).
enum NewSceneRequest {
    static let activityType = "com.butitworks.percolator.open-session"
    private static let hostKey = "host", sessionKey = "session"

    @MainActor static func open(_ target: HostSession?) {
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: activity(for: target), options: nil)
    }

    static func activity(for target: HostSession?) -> NSUserActivity {
        let activity = NSUserActivity(activityType: activityType)
        if let target { activity.userInfo = [hostKey: target.host.rawValue, sessionKey: target.session.description] }
        return activity
    }

    /// The session an activity asks a new scene to show; nil for a plain new window.
    static func target(of activity: NSUserActivity) -> HostSession? {
        guard let host = activity.userInfo?[hostKey] as? String, let session = activity.userInfo?[sessionKey] as? String,
              let ref = HostRef(rawValue: host), let id = SessionID(string: session) else { return nil }
        return HostSession(host: ref, session: id)
    }
}

/// Opens a scene's palette (#1082): its context (the shown host and session, the connected hosts), every built-in
/// plugin and this device's recent picks (`PaletteRecents` in the standard defaults, memory only under `-UITesting`).
@MainActor enum PaletteLauncher {
    static let recentsKey = "paletteRecents"
    /// The recents under `-UITesting` (never the developer's defaults).
    private static var testRecents = PaletteRecents()

    /// `scope`: opens inside it (New Tab ▸ Open…'s, #1428).
    static func model(shell: PaletteShell, target: IOSCommandTarget, scope: String? = nil) -> PaletteModel {
        let connected = shell.hosts.hosts.filter { host in
            if case .connected = host.store.connection { return true }
            return false
        }
        let hosts = connected.map { PaletteHost(ref: $0.ref, name: $0.name) }
        let windowHost = shell.shownHost?.ref ?? .local
        let name = shell.shownHost?.name ?? ""
        let session = shell.shownHost.flatMap { shell.scene.sessionIDOnScreen(in: $0.store) }
        // The agent tab last focused in the shown session (#1318: which agent the agent rows act on).
        let focus = session.flatMap { shell.connection(windowHost)?.store.session($0) }.flatMap { shell.scene.focus(in: $0) }
        var agent: AgentID?
        if case .agent(let id)? = focus { agent = id }
        let context = PaletteContext(
            windowHost: windowHost,
            hosts: hosts.contains { $0.ref == windowHost } ? hosts : [PaletteHost(ref: windowHost, name: name)] + hosts,
            session: session, agent: agent)
        let testing = shell.isUITesting
        var recents = testing ? testRecents : PaletteRecents(data: UserDefaults.standard.data(forKey: recentsKey))
        let model = PaletteModel(
            plugins: plugins(shell: shell, target: target), context: context, usage: recents.usage(at: .now), recents: recents.ids,
            scope: scope)
        model.projectIcons = shell.projectIconCaches
        model.onUsed = { id in
            recents.record(id, at: .now)
            if testing { testRecents = recents } else { UserDefaults.standard.set(recents.encoded(), forKey: recentsKey) }
        }
        return model
    }

    /// All of the Mac's built-in plugins, Files included (#1082).
    private static func plugins(shell: PaletteShell, target: IOSCommandTarget) -> [any PalettePlugin] {
        let source = IOSPaletteSource(hosts: shell.hosts, scope: shell.scope) { host, layout in
            shell.shownHost?.ref == host ? shell.scene.shownSpace(in: layout) : nil
        }
        let actions = IOSPaletteActions(shell: shell)
        return [
            CurrentSessionPalettePlugin(source: source, actions: actions),
            SessionsPalettePlugin(source: source, actions: actions),
            CommandsPalettePlugin(registry: .builtIn, context: target.context, target: target),
            SpacesPalettePlugin(source: source, actions: actions),
            ProjectsPalettePlugin(source: source, actions: actions),
            SettingsPalettePlugin(panes: IOSSettingsSection.allCases.map(\.pane), source: source, actions: actions),
            HostsPalettePlugin(actions: actions),
            FilesPalettePlugin(source: source, actions: actions),
            TranscriptsPalettePlugin(source: source, actions: actions),
            OpenPalettePlugin(source: source, actions: actions),
            GoToLinePalettePlugin(document: target.activeEditor?.document, name: target.activeEditor?.name ?? ""),
        ]
    }
}
