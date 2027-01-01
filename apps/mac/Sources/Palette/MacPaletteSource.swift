import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The built-in plugins' reads (#865) from the app's host stores.
@MainActor final class MacPaletteSource: PaletteSource {
    private let app: AppModel
    /// The window the palette is over: the space it shows.
    private weak var scene: SceneModel?

    init(app: AppModel, scene: SceneModel?) {
        self.app = app
        self.scene = scene
    }

    private func store(_ host: HostRef) -> DaemonStore? { app.scope(for: host)?.store }

    func sessions(on host: HostRef) -> [Session] { store(host)?.sessions ?? [] }
    func projects(on host: HostRef) -> [Project] { store(host)?.projects ?? [] }

    func spaces(on host: HostRef) -> PaletteSpaces? {
        guard let store = store(host), store.supportsSpaces else { return nil }
        let shown = scene.flatMap { $0.selectedHost == host ? $0.shownSpace(in: store.sidebar) : nil }
        return PaletteSpaces(layout: store.sidebar, shown: shown)
    }

    /// The live commands are a warm conversation's (the window's own agent always is).
    func agent(_ agent: AgentID, in session: Session, on host: HostRef) -> PaletteAgent? {
        guard let scope = app.scope(for: host) else { return nil }
        return PaletteAgent(
            agentID: agent, session: session, store: scope.store,
            liveCommands: scope.agentSessions.existing(agent)?.slashCommands ?? [])
    }

    /// The providers the Agents pane offers host defaults for, only while the host is connected (else nothing to set).
    func agentDefaults(on host: HostRef) -> [PaletteAgentDefaults] {
        guard let store = store(host), case .connected = store.connection else { return [] }
        return store.providers.filter { HostSettingKey.agentDefaultProviders.contains($0.id) }.map { info in
            PaletteAgentDefaults(
                provider: info.id, info: store.settingsProvider(for: info.id), catalog: store.modelCatalog(for: info.id),
                current: store.hostSettings?.agentDefaults?[info.id] ?? AgentSettings())
        }
    }

    /// A one-shot `files.search` (no topic, no files subscription: remote daemons answer it unjoined).
    func searchFiles(_ query: String, in session: SessionID, on host: HostRef) async -> [String]? {
        guard let client = store(host)?.client else { return nil }
        return try? await client.searchFiles(session: session, query: query).paths
    }

    /// A failed search (a host without a conversation database) shows nothing.
    func searchHistory(_ params: HistorySearchParams, on host: HostRef) async -> [HistorySearchHit]? {
        guard let client = store(host)?.client else { return nil }
        return try? await client.searchHistory(params).hits
    }

    /// Open…'s built-in tabs; Background Tasks only when one of the session's agents' providers has them.
    func openKinds(in session: SessionID, on host: HostRef) -> [PaletteOpenKind] {
        let kinds: [PaletteOpenKind] = [.terminal, .diff, .files, .browser, .simulator]
        guard let store = store(host), let target = store.session(session),
              target.agents.contains(where: { store.offersTasks(for: $0.id) }) else { return kinds }
        return kinds + [.tasks]
    }

    func openSession(_ id: SessionID, on host: HostRef) -> Session? { store(host)?.session(id) }

    /// The row shows while any agent has tasks (`openKinds`): the selected one when it has, else the first that has.
    func tasksAgent(in session: SessionID, on host: HostRef) -> AgentID? {
        guard let store = store(host), let target = store.session(session) else { return nil }
        let offering = target.agents.map(\.id).filter { store.offersTasks(for: $0) }
        let selected = scene.flatMap { target.tasksAgent(selection: $0.selection(in: target)) }
        return selected.flatMap { offering.contains($0) ? $0 : nil } ?? offering.first
    }

    /// A refused or failed list shows no panels.
    func panels(in session: SessionID, on host: HostRef) async -> [PanelInfo]? {
        try? await store(host)?.listPanels(session: session)
    }
}

/// What the built-in plugins' rows do (#865), on the window that opened the palette. A row of another host's session
/// or project first shows that host (and session) in the window: its follow-up state (tabs, confirmations) is the
/// shown host's only (`SceneModel.clearHostState`).
@MainActor final class MacPaletteActions: PaletteActions {
    private let app: AppModel
    private weak var scene: SceneModel?
    private let openSettingsWindow: @MainActor () -> Void
    private let pasteboard: NSPasteboard

    init(app: AppModel, scene: SceneModel, openSettings: @escaping @MainActor () -> Void, pasteboard: NSPasteboard = .general) {
        self.app = app
        self.scene = scene
        openSettingsWindow = openSettings
        self.pasteboard = pasteboard
    }

    /// The window on `host` (switched to it) and its workspace actions there.
    private func workspace(on host: HostRef) -> (SceneModel, WorkspaceActions)? {
        guard let scene, let store = app.scope(for: host)?.store else { return nil }
        if scene.selectedHost != host { scene.selectHost(host) }
        return (scene, WorkspaceActions(store: store, scene: scene))
    }

    func open(session: SessionID, on host: HostRef, newWindow: Bool) {
        if newWindow { return app.openInNewWindow(host: host, session: session) }
        scene?.show(HostSession(host: host, session: session))
    }

    func newTerminal(in session: SessionID, on host: HostRef) {
        guard let (scene, actions) = workspace(on: host), let target = app.scope(for: host)?.store.session(session) else { return }
        scene.selectedSessionID = session
        Task { await actions.openTerminal(in: target) }
    }

    /// Pushed in this palette (#866), never a second palette.
    func newSession(in project: ProjectID, on host: HostRef) -> PalettePage? {
        guard let (scene, _) = workspace(on: host) else { return nil }
        return PaletteLauncher.newSessionPage(
            NewSessionRequest(project: project, prompt: ""), app: app, scene: scene, window: nil, openSettings: openSettingsWindow)
    }

    /// Pushed in this palette (#916), never a second palette.
    func addProject(on host: HostRef) -> PalettePage? {
        guard let (scene, _) = workspace(on: host), let scope = app.scope(for: host) else { return nil }
        return PaletteLauncher.addProjectPage(group: nil, host: scope, scene: scene, window: nil)
    }

    func renameSession(_ session: SessionID, on host: HostRef) -> PalettePage? {
        guard workspace(on: host) != nil, let store = app.scope(for: host)?.store, let target = store.session(session) else { return nil }
        return Self.renamePage(for: target, store: store)
    }

    /// Pushed in this palette (#1454), never a second palette; its window shows the session the agent joins.
    func newAgent(in session: SessionID, region: LayoutRegion?, on host: HostRef) -> PalettePage? {
        guard let (scene, _) = workspace(on: host) else { return nil }
        scene.selectedSessionID = session
        return PaletteLauncher.newAgentPage(
            in: session, region: region, app: app, scene: scene, window: nil, openSettings: openSettingsWindow)
    }

    func renameAgent(_ agent: AgentID, in session: SessionID, on host: HostRef) -> PalettePage? {
        guard workspace(on: host) != nil, let store = app.scope(for: host)?.store, let target = store.session(session) else { return nil }
        return Self.renamePage(for: agent, in: target, store: store)
    }

    /// Rename Agent's step (#1454); nil when the agent is closed.
    static func renamePage(for agent: AgentID, in session: Session, store: DaemonStore) -> PalettePage? {
        let provider = store.providerInfo(for: session.agents.first { $0.id == agent }?.resolvedProvider)
        return RenameAgentPage.make(agent: agent, in: session, providerName: ProviderDisplay.name(for: provider)) { name in
            try await store.renameAgent(agent, name: name)
        }
    }

    /// Rename Session's step (#867); nil for a session that can't be renamed (archived, workspace missing).
    static func renamePage(for session: Session, store: DaemonStore) -> PalettePage? {
        guard RenameSessionModel.canRename(session) else { return nil }
        return RenameSessionPage.make(session: session) { params in
            try await store.renameSession(params.sessionID, name: params.name, branch: params.branch)
        }
    }

    /// The latest forkable reply of the session's focused (else default) agent, from the conversation already loaded
    /// (a warm one: the window's own agent always is); nil when the provider can't fork, no reply ended a turn yet
    /// or it is a project's workspace.
    private func forkRequest(for session: Session, on host: HostRef) -> ForkRequest? {
        guard let scope = app.scope(for: host), let scene, !session.isProjectWorkspace else { return nil }
        guard let agent = ForkPoint.agent(of: session, focus: scene.focusedSurface(in: session)), let loaded = scope.agentSessions.existing(agent.id) else { return nil }
        return ForkPoint.request(
            session: session, agent: agent, conversation: loaded.conversation, provider: scope.store.providerInfo(for: agent.resolvedProvider))
    }

    func canFork(_ session: Session, on host: HostRef) -> Bool { forkRequest(for: session, on: host) != nil }

    func forkSession(_ session: SessionID, on host: HostRef) -> PalettePage? {
        guard let (scene, _) = workspace(on: host), let scope = app.scope(for: host), let target = scope.store.session(session),
              let request = forkRequest(for: target, on: host) else { return nil }
        return Self.forkPage(for: request, host: scope, scene: scene)
    }

    /// Fork Session's step (#917) at `request`'s reply; the fork opens like a created session while the window still shows
    /// the host (#267). Nil when the session is gone.
    static func forkPage(for request: ForkRequest, host: HostScope, scene: SceneModel) -> PalettePage? {
        let store = host.store, ref = host.ref
        guard store.session(request.sessionID) != nil else { return nil }
        let isGit = store.projects.first { $0.id == request.projectID }?.isGitRepository ?? false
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
                fork: { [weak scene, weak store] params in
                    guard let store else { return }
                    let created = try await store.forkSession(params)
                    scene?.didCreate(created, prompt: nil, on: ref)
                }))
    }

    func showSpace(_ space: SpaceID, on host: HostRef) {
        guard let (scene, _) = workspace(on: host), let store = app.scope(for: host)?.store else { return }
        scene.showSpace(space, in: store)
    }

    /// Worked out from the layout as it is now; the window keeps its host.
    func moveProject(_ project: ProjectID, to space: SpaceID, on host: HostRef) {
        guard let store = app.scope(for: host)?.store else { return }
        let ops = MoveToSpaceMenu.ops(moving: .project(project), to: space, in: store.sidebar)
        guard !ops.isEmpty else { return }
        Task { [weak scene] in
            do { _ = try await store.applySidebar(ops) } catch { scene?.errorMessage = ErrorMessage.text(for: error) }
        }
    }

    /// The project's Settings tab (#1635).
    func openProjectSettings(of project: ProjectID, on host: HostRef) {
        guard let (_, actions) = workspace(on: host) else { return }
        actions.showProjectSettings(project)
    }

    func canSetUp(_ project: Project, on host: HostRef) -> Bool { app.scope(for: host)?.store.canSetUp(project) ?? false }

    func setUp(_ project: ProjectID, on host: HostRef) {
        guard let (_, actions) = workspace(on: host) else { return }
        Task { await actions.setUpProject(project) }
    }

    func archive(session: SessionID, on host: HostRef) {
        guard let (_, actions) = workspace(on: host), let target = app.scope(for: host)?.store.session(session) else { return }
        Task { await actions.requestArchive(target) }
    }

    /// Only turns stop (#439): never asked, and the window keeps its host (nothing shows); a refusal shows in its alert.
    func stopSession(_ session: SessionID, on host: HostRef) {
        guard let store = app.scope(for: host)?.store else { return }
        Task { [weak scene] in
            do { try await store.stopSession(session) } catch { scene?.errorMessage = ErrorMessage.text(for: error) }
        }
    }

    /// The window's Remove Project confirmation (#439), as the project header menu asks it.
    func removeProject(_ project: ProjectID, on host: HostRef) {
        guard let (scene, _) = workspace(on: host), let store = app.scope(for: host)?.store,
              let target = store.projects.first(where: { $0.id == project }) else { return }
        scene.confirmingRemoveProject = RemoveProjectConfirmation(
            project: target, sessions: store.sessions, queue: store.mergeQueue(of: target.id))
    }

    func canRunSetup(_ session: Session, on host: HostRef) -> Bool {
        app.scope(for: host)?.store.canRunSetup(session) ?? false
    }

    /// Run Setup Again (#1374): the new Setup terminal reveals itself; a refusal shows in the window's alert.
    func runSetup(session: SessionID, on host: HostRef) {
        guard let store = app.scope(for: host)?.store else { return }
        Task {
            do { try await store.runSetup(session) } catch { workspace(on: host)?.0.errorMessage = ErrorMessage.text(for: error) }
        }
    }

    func revokeSpawnPlan(session: SessionID, on host: HostRef) {
        guard let store = app.scope(for: host)?.store else { return }
        Task {
            do { try await store.revokeSpawnPlan(sessionID: session) } catch {
                workspace(on: host)?.0.errorMessage = ErrorMessage.text(for: error)
            }
        }
    }

    /// On the window's own session only (#1318): no host switch; a refusal shows in the agent surface's toast.
    func run(_ command: PaletteAgentCommand, agent: AgentID, on host: HostRef) {
        guard let scene, let store = app.scope(for: host)?.store else { return }
        scene.surfaceState(for: agent).run(command, agent: agent, store: store)
    }

    func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func revealInFinder(_ path: String) {
        guard !app.options.isUITesting else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openSettings(pane: String) {
        guard let tab = SettingsTab.palettePanes.first(where: { $0.pane.id == pane })?.tab else { return }
        // A host pane shows the window's host (as Settings > Agents from a banner does); app panes keep the pick.
        if tab.isHostPane, let host = scene?.selectedHost { app.settingsHost = host }
        app.settingsTab = tab
        openSettingsWindow()
    }

    func openHostSettings(_ host: HostRef) {
        app.hostToEdit = host
        openSettingsWindow()
    }

    func setAgentDefault(_ field: HostSettingKey.AgentDefaultField, _ value: String?, provider: ProviderID, on host: HostRef) {
        guard let store = app.scope(for: host)?.store else { return }
        let scene = scene
        Task {
            do {
                try await store.setHostSetting(HostSettingKey.agentDefault(provider, field), AgentsPaneModel.value(forDefault: value))
            } catch {
                scene?.errorMessage = ErrorMessage.text(for: error)
            }
        }
    }

    func openTranscript(_ target: TranscriptTarget, agent: AgentID, in session: SessionID, on host: HostRef) {
        guard let (scene, actions) = workspace(on: host), let found = app.scope(for: host)?.store.session(session) else { return }
        scene.selectedSessionID = session
        // Asked only of a tab that shows, so a refused open leaves nothing to jump to later. After the host switch,
        // which drops the previous host's surface states.
        Task {
            if await actions.openAgentTab(agent, in: found) { scene.surfaceState(for: agent).show(target) }
        }
    }

    func openFile(_ path: String, in session: SessionID, on host: HostRef, reveal: Bool) {
        guard let (scene, actions) = workspace(on: host), let target = app.scope(for: host)?.store.session(session) else { return }
        scene.selectedSessionID = session
        Task {
            if reveal { await actions.revealInFiles(path, in: target) } else { _ = await actions.openPreview(path: path, in: target) }
        }
    }

    /// Open… (#1428): the workspace openers, in `region` (nil: their usual place).
    func open(_ kind: PaletteOpenKind, region: LayoutRegion?, in session: SessionID, on host: HostRef) {
        guard let (scene, actions) = workspace(on: host), let target = app.scope(for: host)?.store.session(session) else { return }
        scene.selectedSessionID = session
        Task {
            switch kind {
            case .terminal: await actions.openTerminal(in: target, region: region)
            case .diff: await actions.openDiff(in: target, region: region)
            case .files: await actions.openFiles(in: target, region: region)
            case .browser: await actions.openBrowser(region: region, in: target)
            case .simulator: await actions.openSimulator(region: region, in: target)
            case .tasks:
                guard let agent = MacPaletteSource(app: app, scene: scene).tasksAgent(in: session, on: host) else { return }
                await actions.openTasks(agent: agent, region: region, in: target)
            }
        }
    }

    /// The new (or existing, same props) panel tab, selected and focused where it landed.
    func openPanel(_ panel: String, props: [String: JSONValue]?, region: LayoutRegion?, in session: SessionID, on host: HostRef) async -> String? {
        guard let (scene, _) = workspace(on: host), let store = app.scope(for: host)?.store else { return nil }
        scene.selectedSessionID = session
        do {
            let tab = try await store.openPanel(session: session, panel: panel, props: props, region: region)
            let layout = store.session(session)?.effectiveLayout ?? SessionLayout()
            scene.willOpen(.panel(tab.id), in: layout.openingRegion(for: .panel(tab.id), named: region), session: session)
            return nil
        } catch {
            return ErrorMessage.text(for: error)
        }
    }

    func showError(_ message: String) { scene?.errorMessage = message }
}

extension SettingsTab {
    /// Shows one host's settings (`HostPaneContainer`), not the app's.
    var isHostPane: Bool { self != .general && self != .hosts }

    /// The Settings window's panes as palette rows, in sidebar order (titles and symbols as `SettingsView` shows them).
    static let palettePanes: [(tab: SettingsTab, pane: PaletteSettingsPane)] = [
        (.general, PaletteSettingsPane(id: "general", title: String(localized: "General"), symbol: "gearshape", keywords: ["appearance"])),
        (.notifications, PaletteSettingsPane(
            id: "notifications", title: String(localized: "Notifications"), symbol: "bell",
            keywords: ["alerts", "banners", "permission"])),
        (.hosts, PaletteSettingsPane(id: "hosts", title: String(localized: "Hosts"), symbol: "desktopcomputer", keywords: ["remote", "pair"])),
        (.agents, PaletteSettingsPane(id: "agents", title: String(localized: "Agents"), symbol: "cpu", keywords: ["cli", "model", "provider"])),
        (.accounts, PaletteSettingsPane(id: "accounts", title: String(localized: "Accounts"), symbol: "person.2", keywords: ["login", "usage"])),
        (.remoteAccess, PaletteSettingsPane(
            id: "remote-access", title: String(localized: "Remote"), symbol: "antenna.radiowaves.left.and.right",
            keywords: ["remote access", "devices", "pair", "iphone", "tailscale", "network"])),
        (.buildQueue, PaletteSettingsPane(id: "build-queue", title: String(localized: "Build queue"), symbol: "hammer", keywords: ["slots", "xcode"])),
        (.simulators, PaletteSettingsPane(
            id: "simulators", title: String(localized: "Simulators"), symbol: "iphone", keywords: ["simulator services", "memory"])),
        (.panels, PaletteSettingsPane(
            id: "panels", title: String(localized: "Panels"), symbol: "rectangle.3.group", keywords: ["refresh", "interval", "approve"])),
        (.sessionNaming, PaletteSettingsPane(id: "session-naming", title: String(localized: "Session naming"), symbol: "textformat", keywords: ["rename"])),
    ]
}
