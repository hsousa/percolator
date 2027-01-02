import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Opens a window's palette (#863) with its context: the window's host and session, the connected hosts, the built-in
/// plugins (#865: sessions, the registry's commands #864, projects, settings, hosts, files; under `-UITesting` a stub
/// before them) and this client's recent picks (`PaletteRecents`, kept in the app's defaults; in memory under UI tests).
/// Whether the palette was closed by a New Session commit whose answer is still pending.
@MainActor private final class Committed {
    var value = false
}

@MainActor enum PaletteLauncher {
    static let recentsKey = "paletteRecents"
    /// The recents under `-UITesting` (never the developer's defaults).
    private static var testRecents = PaletteRecents()

    /// `target` = the window's commands (its context is read as the palette opens); `scope` opens inside it (⌘F), `query`
    /// typed in it (⌘L's `:`, #1171), `destination` the Open… chip's place (a region's +, #1509).
    static func toggle(
        app: AppModel, scene: SceneModel, window: NSWindow?, target: MacCommandTarget, scope: String? = nil, query: String = "",
        destination: PaletteDestination = .auto
    ) {
        guard let window = window ?? NSApp.keyWindow else { return }
        PalettePresenter.shared.toggle(over: window, onClosed: { [weak scene] in scene?.palette = nil }, make: {
            let connected = app.scopes.filter { scope in
                if case .connected = scope.store.connection { return true }
                return false
            }
            let hosts = connected.map { PaletteHost(ref: $0.ref, name: $0.connection.name) }
            let windowHost = scene.selectedHost
            let context = PaletteContext(
                windowHost: windowHost,
                hosts: hosts.contains { $0.ref == windowHost } ? hosts : [PaletteHost(ref: windowHost, name: "")] + hosts,
                session: target.actions.flatMap { scene.sessionIDOnScreen(in: $0.store) }, agent: target.actions?.focusedAgent,
                project: target.actions?.currentProject, destination: destination)
            let testing = app.options.isUITesting
            var recents = testing ? testRecents : PaletteRecents(data: UserDefaults.standard.data(forKey: recentsKey))
            let model = PaletteModel(
                plugins: plugins(app: app, scene: scene, target: target), context: context, usage: recents.usage(at: .now),
                recents: recents.ids, scope: scope)
            model.query = query
            model.projectIcons = projectIcons(app)
            model.onUsed = { id in
                recents.record(id, at: .now)
                if testing { testRecents = recents } else { UserDefaults.standard.set(recents.encoded(), forKey: recentsKey) }
            }
            scene.palette = model
            return model
        })
    }

    /// Each host's icon cache (image icons on project rows).
    private static func projectIcons(_ app: AppModel) -> PaletteProjectIcons {
        PaletteProjectIcons { [weak app] host in app?.scope(for: host)?.projectIcons }
    }

    /// Opens `window`'s palette on New Session (#866) for `request` (`newSessionPage`). A palette already up over the
    /// window closes first; nothing opens without a page.
    static func openNewSession(
        _ request: NewSessionRequest, app: AppModel, scene: SceneModel, window: NSWindow?, openSettings: @escaping @MainActor () -> Void
    ) {
        guard let window = paletteParent(window),
              let page = newSessionPage(request, app: app, scene: scene, window: window, openSettings: openSettings) else { return }
        open(page, app: app, scene: scene, window: window)
    }

    /// Opens `window`'s palette on Rename Session (#867) for `session`; nothing opens when it is gone or can't be renamed.
    static func openRename(_ session: SessionID, app: AppModel, scene: SceneModel, window: NSWindow?) {
        let store = app.shownScope(for: scene.selectedHost).store
        guard let window = paletteParent(window), let target = store.session(session), let page = MacPaletteActions.renamePage(for: target, store: store) else { return }
        open(page, app: app, scene: scene, window: window)
    }

    /// Opens `window`'s palette on Rename Agent (#1454); nothing opens when it is closed.
    static func openRename(agent: AgentID, app: AppModel, scene: SceneModel, window: NSWindow?) {
        let store = app.shownScope(for: scene.selectedHost).store
        guard let window = paletteParent(window), let session = store.sessions.first(where: { $0.agents.contains { $0.id == agent } }),
              let page = MacPaletteActions.renamePage(for: agent, in: session, store: store) else { return }
        open(page, app: app, scene: scene, window: window)
    }

    /// Opens `window`'s palette on Fork Session (#917) at `request`'s reply; nothing opens when the session is gone.
    static func openFork(_ request: ForkRequest, app: AppModel, scene: SceneModel, window: NSWindow?) {
        let host = app.shownScope(for: scene.selectedHost)
        guard let window = paletteParent(window), let page = MacPaletteActions.forkPage(for: request, host: host, scene: scene) else { return }
        open(page, app: app, scene: scene, window: window)
    }

    /// Opens `window`'s palette on Add Project (#916) for the shown host; nothing opens without a connected host.
    static func openAddProject(group: GroupID?, clone: String? = nil, app: AppModel, scene: SceneModel, window: NSWindow?) {
        guard let window = paletteParent(window), let page = addProjectPage(group: group, clone: clone, host: app.shownScope(for: scene.selectedHost), scene: scene, window: window)
        else { return }
        open(page, app: app, scene: scene, window: window)
    }

    /// Add Project's step on `host` (#916), opened on its own or pushed in a palette already up: what it adds (or shows)
    /// is selected in `scene`, joins `group` when the step came from one, and closes the palette over `window`. Nil
    /// while the host isn't connected (nothing to browse). `clone`: the address Clone is filled in with (#1726).
    static func addProjectPage(group: GroupID?, clone: String? = nil, host: HostScope, scene: SceneModel, window: NSWindow?) -> PalettePage? {
        let store = host.store
        guard case .connected = store.connection else { return nil }
        // The group's space, else the one the window shows, until the person picks another (#1725).
        let placement = ProjectPlacement(store: store) { [weak scene] in scene?.spaceForNewProject(in: group, store: store) }
        let joined: @MainActor (SpaceID?) -> GroupID? = { ClientSceneState.groupForNewProject(group, space: $0, layout: store.sidebar) }
        let draft = AddProjectDraft(
            store: store, hostName: host.connection.name, isLocal: host.ref == .local, placement: placement, address: clone,
            isShown: { [weak window] draft in window.flatMap { PalettePresenter.shared.model(over: $0) }?.addProject === draft },
            added: { [weak scene, weak window] project, space in
                scene?.projectAdded(project, into: joined(space), store: store)
                if let window, let model = PalettePresenter.shared.model(over: window) { model.close() }
            },
            // The person went on: what they look at stays.
            clonedUnseen: { [weak scene] project, space in scene?.join(project, to: joined(space), store: store) },
            failedUnseen: { [weak scene] text in scene?.errorMessage = text })
        return AddProjectPage.make(draft)
    }

    /// A remote link (#1411) over every connected host: one project is shown; several open the picker; none opens Add
    /// Project on Clone, filled in with it (with a host choice first when several hosts could). No connected host: the alert.
    static func openRemote(_ remote: RemoteRequest, app: AppModel, scene: SceneModel, window: NSWindow?) {
        let name: (HostRef) -> String = { app.scope(for: $0)?.connection.name ?? $0.rawValue }
        let show: @MainActor @Sendable (RemoteMatch) -> Void = { [weak app, weak scene] match in
            guard let app, let scene, let store = app.scope(for: match.host)?.store else { return }
            // Its host first (another host clears the window's transient state), then its page.
            scene.selectHost(match.host)
            scene.show(project: match.project, layout: store.sidebar, projects: store.projects)
        }
        let addPage: @MainActor @Sendable (HostRef) -> PalettePage? = { [weak app, weak scene] host in
            guard let app, let scene, let scope = app.scope(for: host) else { return nil }
            scene.selectHost(host)
            return addProjectPage(group: nil, clone: remote.address, host: scope, scene: scene, window: paletteParent(window))
        }
        let page: PalettePage?, key = remote.key
        switch GitRemoteRoute.resolve(key, hosts: app.hosts.remoteRouteHosts) {
        case .one(let match):
            show(match)
            return
        case .several(let matches):
            page = RemoteRoutePages.picker(key, matches: matches, hostName: name, open: show)
        case .none(let hosts) where hosts.count == 1:
            page = addPage(hosts[0])
        case .none(let hosts) where hosts.isEmpty:
            scene.errorMessage = String(localized: "No connected host to open \(key.description) on.")
            return
        case .none(let hosts):
            page = RemoteRoutePages.hostChoice(key, hosts: hosts, hostName: name, add: addPage)
        }
        guard let page, let window = paletteParent(window) else { return }
        open(page, app: app, scene: scene, window: window)
    }

    /// A palette over `window` that starts on `page` (one already up closes first).
    private static func open(_ page: PalettePage, app: AppModel, scene: SceneModel, window: NSWindow) {
        let host = app.shownScope(for: scene.selectedHost)
        PalettePresenter.shared.close(over: window)
        PalettePresenter.shared.toggle(over: window) {
            let model = PaletteModel(
                plugins: [], context: PaletteContext(windowHost: host.ref, hosts: [PaletteHost(ref: host.ref, name: host.connection.name)]),
                page: page)
            model.projectIcons = projectIcons(app)
            return model
        }
    }

    /// New Session's page for `request` (#866), opened by ⌘N or pushed in a palette already up (its rows, its New Session
    /// command): the window's draft on its shown host (made on the request's project, else the shown session's, else the
    /// first). Nil without a connected host with a project. A create opens its session only while a palette over the
    /// window still shows that draft (dismissed meanwhile: it is just listed, #267); a refusal no palette shows (an
    /// approval took key and closed it) goes to the window's alert.
    static func newSessionPage(
        _ request: NewSessionRequest, app: AppModel, scene: SceneModel, window: NSWindow?, openSettings: @escaping @MainActor () -> Void
    ) -> PalettePage? {
        guard let window = paletteParent(window) else { return nil }
        let host = app.shownScope(for: scene.selectedHost)
        if let issue = request.issue {
            return issuePage(issue, tabProject: request.project, host: host, app: app, scene: scene, window: window, openSettings: openSettings)
        }
        let fallback = scene.selectedSession(in: host.store)?.projectID ?? scene.selectedProjectID
        guard case .connected = host.store.connection,
              let draft = scene.newSessionDraft(on: host.ref, source: host.store, for: request, fallback: fallback) else { return nil }
        return page(of: draft, app: app, scene: scene, window: window, openSettings: openSettings)
    }

    /// New Session on an issue (#1617): its own draft, in the project whose remote is the issue's repository, or the project
    /// step first when none or several are (`WorkItemProject`). A draft the person wrote in reopens where it was.
    private static func issuePage(
        _ issue: NewSessionRequest.Issue, tabProject: ProjectID?, host: HostScope, app: AppModel, scene: SceneModel, window: NSWindow,
        openSettings: @escaping @MainActor () -> Void
    ) -> PalettePage? {
        guard case .connected = host.store.connection else { return nil }
        let open: @MainActor @Sendable (ProjectID) -> PalettePage? = { [weak app, weak scene, weak host, weak window] project in
            guard let app, let scene, let host, let window, let draft = scene.workItemDrafts.draft(
                for: issue.item, title: issue.title, on: host.ref, source: host.store, project: project) else { return nil }
            return page(of: draft, app: app, scene: scene, window: window, openSettings: openSettings)
        }
        if let kept = scene.workItemDrafts.project(of: issue.item, on: host.ref, source: host.store) { return open(kept) }
        switch WorkItemProject.resolve(issue.item, tabProject: tabProject, projects: host.store.projects) {
        case .project(let project): return open(project)
        case .choose(let projects): return NewSessionDrafts.projectStep(projects, on: host.ref, open: open)
        }
    }

    /// `draft`'s page, wired to this window: what it creates opens here.
    private static func page(
        of draft: NewSessionDraft, app: AppModel, scene: SceneModel, window: NSWindow, openSettings: @escaping @MainActor () -> Void
    ) -> PalettePage {
        let ref = draft.host
        let (showing, committed) = wire(draft, app: app, scene: scene, window: window, openSettings: openSettings)
        // The session's row is in the sidebar: open it now, not after the answer (the prompt start and naming follow).
        draft.onListed = { [weak scene] session in
            guard committed.value || showing() != nil else { return }
            scene?.didList(session, on: ref)
        }
        draft.onCreated = { [weak scene, weak draft] created, prompt in
            let wasCommitted = committed.value
            committed.value = false
            guard wasCommitted || showing() != nil else { return }
            scene?.didCreate(created, prompt: prompt, on: ref, inBackground: draft?.createdInBackground == true)
            showing()?.close()
        }
        return draft.page
    }

    /// New Agent's page for `session` (#1454), opened from Open…: the window's draft for it. The
    /// agent's tab opens (in `region`, nil: main) once listed, under the same rules as New Session's.
    static func newAgentPage(
        in session: SessionID, region: LayoutRegion?, app: AppModel, scene: SceneModel, window: NSWindow?,
        openSettings: @escaping @MainActor () -> Void
    ) -> PalettePage? {
        let host = app.shownScope(for: scene.selectedHost), ref = host.ref
        guard let window = paletteParent(window), case .connected = host.store.connection,
              let target = host.store.session(session), target.status != .archived else { return nil }
        let draft = scene.newAgentDrafts.draft(in: target, on: ref, source: host.store)
        draft.region = region
        let (showing, committed) = wire(draft, app: app, scene: scene, window: window, openSettings: openSettings)
        draft.onAgentListed = { [weak scene, weak draft, store = host.store] agent, session in
            guard committed.value || showing() != nil else { return }
            let region = draft?.region
            Task { await scene?.didList(agent, in: session, region: region, on: ref, store: store) }
        }
        draft.onCreated = { [weak scene] created, prompt in
            committed.value = false
            scene?.didCreateAgent(created, prompt: prompt, on: ref)
            showing()?.close()
        }
        return draft.page
    }

    /// What both composers' pages share: a commit closes the palette at once, and a refusal it no longer shows goes to the
    /// window's alert. Answers the palette showing `draft` (nil: none) and whether a commit closed it: its answer then still
    /// opens what it made (only a palette dismissed BEFORE the commit leaves it just listed, #267).
    private static func wire(
        _ draft: NewSessionDraft, app: AppModel, scene: SceneModel, window: NSWindow, openSettings: @escaping @MainActor () -> Void
    ) -> (showing: @MainActor () -> PaletteModel?, committed: Committed) {
        let ref = draft.host
        let showing = { @MainActor [weak window, weak draft] () -> PaletteModel? in
            guard let window, let draft, let model = PalettePresenter.shared.model(over: window), model.newSession === draft else { return nil }
            return model
        }
        let committed = Committed()
        draft.onCommitted = {
            guard let model = showing() else { return }
            committed.value = true
            model.close()
        }
        draft.onRefused = { [weak scene, weak draft] text in
            committed.value = false
            if let scene, let draft { scene.refusedDrafts.add(draft, current: scene.newSessionDrafts[ref]) }
            if showing() == nil { scene?.errorMessage = text }
        }
        draft.onSetUp = { [weak app] provider in app?.openAgentsSettings(host: ref, provider: provider, open: openSettings) }
        return (showing, committed)
    }

    /// The window a palette goes over: `window`, else the key one; a palette row asking: its panel is key, the window is
    /// its parent.
    static func paletteParent(_ window: NSWindow?) -> NSWindow? {
        (window ?? NSApp.keyWindow).map { ($0 as? PalettePanel)?.parent ?? $0 }
    }

    private static func plugins(app: AppModel, scene: SceneModel, target: MacCommandTarget) -> [any PalettePlugin] {
        let source = MacPaletteSource(app: app, scene: scene)
        let actions = MacPaletteActions(app: app, scene: scene, openSettings: target.openSettings)
        let builtIn: [any PalettePlugin] = [
            CurrentSessionPalettePlugin(source: source, actions: actions),
            SessionsPalettePlugin(source: source, actions: actions),
            CommandsPalettePlugin(registry: .builtIn, context: target.context, target: target),
            OpenPalettePlugin(source: source, actions: actions),
            SpacesPalettePlugin(source: source, actions: actions),
            ProjectsPalettePlugin(source: source, actions: actions),
            SettingsPalettePlugin(panes: SettingsTab.palettePanes.map(\.pane), source: source, actions: actions),
            HostsPalettePlugin(actions: actions),
            FilesPalettePlugin(source: source, actions: actions),
            TranscriptsPalettePlugin(source: source, actions: actions),
            GoToLinePalettePlugin(document: target.actions?.focusedEditor?.document, name: target.actions?.focusedEditor?.name ?? ""),
        ]
        return (app.options.isUITesting ? [UITestPalettePlugin(scene: scene)] : []) + builtIn
    }
}

/// The `-UITesting` stub (`CommandPaletteUITests`): a command with two actions, a pushed list, a scope. Its runs show
/// as the window's alert text, which the test reads.
@MainActor final class UITestPalettePlugin: PalettePlugin {
    let id = "ui-test"
    let sections = [
        PaletteSection(id: "ui-test-commands", title: "Test Commands", order: 0),
        PaletteSection(id: "ui-test-colors", title: "Colors", order: 1),
    ]
    let scopes = [PaletteScope(id: "ui-test-colors", title: "Colors", sections: ["ui-test-colors"])]
    private weak var scene: SceneModel?

    init(scene: SceneModel) {
        self.scene = scene
    }

    func items(in context: PaletteContext) -> [PaletteItem] {
        let colors = ["Red", "Blue"].map { color(named: $0) }
        let pick = PalettePage(id: "ui-test-pick", title: "Pick a Color", content: .list(colors))
        return [
            PaletteItem(id: "ui-test-hello", title: "Say Hello", symbol: "hand.wave", section: "ui-test-commands", actions: [
                ran("Hello"), PaletteAction(id: "goodbye", title: "Say Goodbye") { [weak scene] in
                    scene?.errorMessage = "Palette ran Goodbye"
                },
            ]),
            PaletteItem(id: "ui-test-pick", title: "Pick a Color", section: "ui-test-commands", actions: [
                PaletteAction(id: "pick", title: "Pick…", effect: .push(pick)),
            ]),
        ] + colors
    }

    func emptyStateItems(in context: PaletteContext) -> [PaletteItem] {
        items(in: context).filter { $0.section == "ui-test-commands" }
    }

    private func color(named name: String) -> PaletteItem {
        PaletteItem(id: "ui-test-color-\(name.lowercased())", title: name, section: "ui-test-colors", actions: [ran(name)])
    }

    private func ran(_ what: String) -> PaletteAction {
        PaletteAction(id: "run", title: "Run") { [weak scene] in scene?.errorMessage = "Palette ran \(what)" }
    }
}
