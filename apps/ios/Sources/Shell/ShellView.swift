import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UIKit

/// The app shell (#430, #434): the shown host's sessions list as the sidebar and the selected session as the detail.
/// `NavigationSplitView` collapses to the list at compact width and splits at regular width, live (a foldable switches
/// while open); the selection (host + session, `ClientSceneState`) lives here, so it survives the switch.
struct ShellView: View {
    let app: AppModel
    let hosts: HostsStore
    let flavor: AppFlavor

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Tells this scene's report from other scenes' (iPad windows) in `AppModel.setShown`.
    @State private var sceneID = UUID()
    /// The scene's `ClientSceneState`, encoded: shown host, selected session, collapsed groups.
    @SceneStorage("scene") private var storedScene = ""
    @State private var scene = ClientSceneState()
    /// View state kept outside the views (ADR 0016, #796): per agent and per session, for the shown host only.
    @State private var memory = SceneViewMemory()
    @State private var restored = false
    /// Unobserved: agent tabs make drafts from their bodies.
    @State private var drafts = ComposerDrafts()
    @State private var sheet: Sheet?
    /// The pairing sheet while it is up, presented by its own `sheet(item:)` (one model per presentation: a new pairing
    /// starts fresh; SwiftUI keeps the dismissed one for the animation).
    @State private var pairing: PairingSheetModel?
    /// The shown session's panel settings (#1568); cleared when another session is shown.
    @State private var panelSettings: PanelSettingsSheetModel?
    /// Regular width shows the list beside the detail unless the person hid it; compact ignores it. Kept per scene and
    /// written only by the person at regular width while active: a background snapshot or a compact pass (a foldable)
    /// never collapses it.
    @SceneStorage("sidebarHidden") private var sidebarHidden = false
    /// The host whose content this scene showed last (nil while it shows a host state): it stays up while that host's store
    /// dials back in (`HostStateModel.replacesContent(showedContent:connection:)`), e.g. back from the background.
    @State private var contentHost: HostRef?
    /// The palette while it is up (#1082): a sheet at compact width, a floating panel at regular.
    @State private var palette: PalettePresentation?
    /// A palette action's refusal outside the workspace (archive, host defaults).
    @State private var actionError: String?
    /// What a palette row presents once the palette's sheet is gone (two sheets can't show at once).
    @State private var afterPalette: (@MainActor () -> Void)?
    /// A palette opened over Settings (⌕/⌘K, or ✎/⌘N's New Session): shown once that sheet is gone.
    @State private var paletteAfterSheet: (@MainActor () -> Void)?
    /// The width class palette actions read when they run (the palette outlives a switch).
    @State private var width = SceneWidth()
    /// An iPad New Window's session, until its host is in this scene's list.
    @State private var newWindowTarget: HostSession?
    /// New Session's drafts, one per host (#1083): kept while the scene lives (✎ / ⌘N reopens one), dropped with it.
    @State private var newSessionDrafts = NewSessionDrafts()
    /// New Session's on issues (#1617), kept and dropped alike, and the title lookup one waits for.
    @State private var workItemDrafts = WorkItemDrafts()
    @State private var workItemStarter = WorkItemStarter()
    /// New Agent's drafts, one per session (#1454), kept and dropped alike.
    @State private var newAgentDrafts = NewAgentDrafts()
    /// The agents' tabs the workspace last said it shows (`SessionWorkspace.reportShown`).
    @State private var shownAgents: ShownAgentTabs?
    /// Archive and Remove Project questions (#439).
    @State private var prompts = SessionControlPrompts()
    /// New / Edit Space and Remove Space (#1582).
    @State private var spaces = SpacePrompts()

    enum Sheet: Identifiable, Hashable {
        /// On a section (a palette Settings row), else the top; with a page pushed (#1099), if any.
        case settings(IOSSettingsSection?, IOSSettingsRoute? = nil)
        /// The host's build queue (#708).
        case buildQueue(HostRef)
        /// A landing's output (#1593).
        case mergeQueueLog(HostRef, MergeQueueLogRequest)
        var id: Self { self }
    }

    /// No Settings, pairing, palette or alert up: an approval sheet may present.
    private var nothingElseUp: Bool {
        nothingButPromptsUp && !prompts.isPresenting
    }

    private var nothingButPromptsUp: Bool {
        sheet == nil && spaces.sheet == nil && panelSettings == nil && pairing == nil && palette == nil && actionError == nil
    }

    /// Stands in only while notifications are unavailable (then nothing reads it but this scene).
    @State private var ownPersonScenes = PersonApprovalScenes()

    private var personScenes: PersonApprovalScenes { app.notifications?.personScenes ?? ownPersonScenes }

    private var shown: HostConnection? {
        HostButtonModel.shownHost(in: hosts, selected: scene.selectedHost ?? .local)
    }

    private var showsSettings: Bool { if case .settings = sheet { true } else { false } }

    var body: some View {
        NavigationSplitView(columnVisibility: columns) {
            sidebar
                .toolbar { toolbar }
        } detail: {
            // Here, not on the workspace: it goes away with its session.
            detail.onChange(of: sessionIDOnScreen) { panelSettings = nil }
        }
        .sheet(item: $sheet, onDismiss: openPaletteAfterSheet) { sheet in
            switch sheet {
            case .settings(let section, let route):
                SettingsSheet(
                    hosts: hosts, flavor: flavor, push: app.push, section: section, route: route,
                    icons: { app.scopes?.scope(for: $0)?.projectIcons }, lateError: $actionError, pair: showPairing,
                    isUITesting: app.isUITesting)
            case .buildQueue(let ref): buildQueue(on: ref)
            case .mergeQueueLog(let ref, let request):
                if let store = hosts.connection(for: ref)?.store {
                    // A host's new store (another route, a new invitation) needs a new model.
                    MergeQueueLogSheet(request: request, store: store, scope: app.scopes?.scope(for: ref)) { session in
                        self.sheet = nil
                        guard shown?.ref == ref else { return }
                        pickingScene.wrappedValue.show(session, in: store)
                    }
                    .id(ObjectIdentifier(store))
                } else {
                    hostUnavailable
                }
            }
        }
        .sheet(item: $spaces.sheet, onDismiss: openPaletteAfterSheet) { spaceSheet($0) }
        .background { SpaceFollower(host: shown, scene: $scene, spaces: spaces, restoring: restoresSpaces) }
        // The first host paired is the moment to ask for notifications (#1128), never the first launch.
        // The demo host (#485) neither asks for notifications nor counts as paired: a real host connecting ends it.
        .onChange(of: hosts.remotes.contains { !$0.isDemo && { if case .connected = $0.store.connection { true } else { false } }($0) }) { _, connected in
            guard connected else { return }
            if let push = app.push { Task { await push.askIfUndecided() } }
            Task { await hosts.endDemoIfPaired() }
        }
        // The demo's bar (#485): above the bottom bar, on every screen of the demo host.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if hosts.demo != nil, !app.hidesDemoBar { DemoBar(pair: showPairing) }
        }
        .sheet(item: $pairing) { model in
            PairHostSheet(model: model, flavor: flavor, scanLink: app.scanLink)
        }
        .sheet(item: compactPalette, onDismiss: runAfterPalette, content: { presentation in
            PaletteSheet(model: presentation.model)
        })
        .overlay {
            if sizeClass == .regular, let palette {
                PaletteFloatingPanel(model: palette.model)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: palette?.id)
        // Settings shows it itself while it is up.
        .alert("Couldn’t do that", isPresented: Binding(get: { actionError != nil && !showsSettings }, set: { if !$0 { actionError = nil } })) {
            // What the demo can't do offers the way out (#485).
            if actionError == ErrorMessage.demoRefusalText {
                Button("Pair a Host") { showPairing() }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .sessionControlDialogs(
            prompts, eligible: nothingButPromptsUp
        ) { IOSPaletteActions(shell: paletteShell) }
        // The shown host's person approvals (#1141), while nothing else is up.
        .personApprovals(
            host: shown, active: scenePhase == .active, eligible: nothingElseUp, sceneID: sceneID, scenes: personScenes)
        .focusedSceneValue(\.sceneCommands, SceneCommandFocus(context: commandTarget.context, target: commandTarget))
        // iPad New Window from a palette row (#1082): this new scene shows that session.
        .onContinueUserActivity(NewSceneRequest.activityType) { activity in
            newWindowTarget = NewSceneRequest.target(of: activity)
            showNewWindowTarget()
        }
        // The window's width (#1263): the split's 900 pt threshold names window widths (Duo, iPad landscape).
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width.window = $0 }
        // A remote link (#1411) waits for the hosts; a `percolator(-dev)://pair` link (anything else) goes to the pairing
        // sheet, which confirms it (never pairs by itself).
        .onOpenURL { url in
            if case .openRemote(let remote) = AppURLRoute.parse(url, localHost: nil, scheme: flavor.urlScheme) {
                app.routes.requestRemote(remote)
                return
            }
            showPairing()
            pairing?.open(url: url.absoluteString)
        }
        #if DEBUG
        // Over everything (a pushed detail hides the sidebar's toolbar), test runs only.
        .overlay(alignment: .bottomTrailing) {
            if app.isUITesting { DebugSizeClassButton().padding(.trailing, 24).padding(.bottom, 90) }
        }
        #endif
        .onAppear(perform: restore)
        .onChange(of: hosts.hosts.map(\.ref), initial: true) { _, refs in
            scene = scene.reconciled(withHosts: Set(refs))
            scene.showFirstHostIfNeeded(among: refs)
            showNewWindowTarget()
        }
        .onChange(of: liveSessionIDs, initial: true) { reconcileLive() }
        .onChange(of: shown?.ref, initial: true) { _, ref in
            memory.show(host: ref)
            workItemStarter.cancel()
            spaces.clear()
        }
        .onChange(of: liveSessions, initial: true) { _, live in
            guard let live else { return }
            memory.retain(sessions: live.sessions)
            if let host = shown?.ref { newAgentDrafts.prune(on: host, keeping: live.sessions) }
        }
        .onChange(of: liveGroupIDs, initial: true) { reconcileLive() }
        .onChange(of: liveProjectIDs, initial: true) { reconcileLive() }
        .onChange(of: shownAnchor, initial: true) { _, anchor in expand(anchor) }
        .onChange(of: shownProjectAnchor, initial: true) { _, anchor in expand(anchor) }
        // A workspace (ADR 0067), however it was selected: its project shows.
        .onChange(of: selectedWorkspaceProject, initial: true) { _, project in
            if project != nil { reconcileLive() }
        }
        .onChange(of: scene) { old, state in
            memory.notes.sceneChanged(from: old, to: state)
            guard restored else { return }
            storedScene = state.encoded()
        }
        .onChange(of: liveAgents) { _, live in drafts.prune(live) }
        .onChange(of: scenePhase) { _, phase in if phase != .active { drafts.flush() } }
        .onChange(of: ShownContent(host: shown?.ref, replaces: shownReplacesContent), initial: true) { _, shown in
            contentHost = shown.replaces ? nil : shown.host
        }
        // Keyed on the hosts' stores too: a replaced store (new route, re-pairing) starts empty and needs the set again.
        .onChange(of: shownReport, initial: true) { _, report in
            app.setShown(sceneID, report.session, agents: report.agents, panelTabs: report.panelTabs, hosts: hosts)
        }
        .onChange(of: draftHostsKey) {
            newSessionDrafts.prune(draftHosts)
            workItemDrafts.prune(draftHosts)
            newAgentDrafts.prune(hosts: Set(hosts.hosts.map(\.ref)))
        }
        // Before any New Session can open: its drafts' Files then attach the UI test's file (#909).
        .onAppear {
            newSessionDrafts.testAttachFile = app.testAttachFile
            workItemDrafts.testAttachFile = app.testAttachFile
        }
        // A tapped notification (#438): shown once its host is linked and has the session, by the active scene.
        .onChange(of: routeKey, initial: true) { takeRoute() }
        #if DEBUG
        .overlay(alignment: .bottom) {
            if let notifications = app.notifications, let recorder = notifications.recorder {
                DebugNotificationList(list: recorder.list) { await notifications.handle($0) }
                    .padding(.bottom, 140)
            }
        }
        #endif
        .onDisappear {
            app.setShown(sceneID, nil, hosts: hosts)
            newSessionDrafts.removeAll()
            workItemDrafts.removeAll()
            workItemStarter.cancel()
            newAgentDrafts.prune(hosts: [])
        }
    }

    private struct RouteKey: Equatable {
        let selection: HostSession?
        let readiness: PendingRoutes.Readiness?
        let host: HostRef?
        let remote: RemoteRequest?
        let remoteReady: Bool
        /// Pairing holds a remote link: closing it takes the link.
        let pairing: Bool
        let active: Bool
    }

    private var routeKey: RouteKey {
        RouteKey(
            selection: app.routes.selection, readiness: app.routes.selection.map(readiness), host: app.routes.hostSelection,
            remote: app.routes.remote, remoteReady: app.routes.remoteWaitOver || hosts.hostsSettled, pairing: pairing != nil,
            active: scenePhase == .active)
    }

    /// Whether `target` can be shown now: its host linked with the session (`.ready`), not linked yet (`.waiting`),
    /// unknown or linked without it (`.gone`).
    private func readiness(_ target: HostSession) -> PendingRoutes.Readiness {
        guard let host = hosts.connection(for: target.host) else { return .gone }
        guard case .connected = host.store.connection else { return .waiting }
        return host.store.session(target.session) != nil ? .ready : .gone
    }

    private func takeRoute() {
        guard scenePhase == .active else { return }
        // Read first: taking the selection clears it.
        let agent = app.routes.agent
        if let target = app.routes.takeSelection(readiness: readiness) {
            let shell = paletteShell
            if let (host, session) = shell.show(target.session, on: target.host), let agent {
                shell.workspace(session, on: host).showAgent(agent)
            }
        }
        if let host = app.routes.takeHost(isKnown: { ref in hosts.hosts.contains { $0.ref == ref } }) {
            scene.selectHost(host)
        }
        // Pairing keeps the screen: the link waits for it.
        if pairing == nil, let remote = app.routes.takeRemote(hostsSettled: hosts.hostsSettled) { openRemote(remote) }
    }

    /// A remote link (#1411) over every connected host: one project is shown; several open the picker; none opens Add
    /// Project on Clone, filled in with it (with a host choice first when several hosts could). No connected host: the alert.
    private func openRemote(_ remote: RemoteRequest) {
        let key = remote.key
        let actions = IOSPaletteActions(shell: paletteShell)
        let name: (HostRef) -> String = { ref in hosts.connection(for: ref)?.name ?? ref.rawValue }
        let show: @MainActor @Sendable (RemoteMatch) -> Void = { match in
            palette?.model.close()
            scene.selectHost(match.host)
            scene.selectedProject = match.project.id
        }
        let page: PalettePage?
        switch GitRemoteRoute.resolve(key, hosts: hosts.remoteRouteHosts) {
        case .one(let match):
            show(match)
            return
        case .several(let matches):
            page = RemoteRoutePages.picker(key, matches: matches, hostName: name, open: show)
        case .none(let refs) where refs.count == 1:
            page = actions.addProject(on: refs[0], group: nil, clone: remote.address)
        case .none(let refs) where refs.isEmpty:
            actionError = String(localized: "No connected host to open \(key.description) on.")
            return
        case .none(let refs):
            page = RemoteRoutePages.hostChoice(key, hosts: refs, hostName: name) { actions.addProject(on: $0, group: nil, clone: remote.address) }
        }
        if let page { openPalette(on: page) }
    }

    private var columns: Binding<NavigationSplitViewVisibility> {
        Binding(get: { sidebarHidden ? .detailOnly : .all }, set: { new in
            guard scenePhase == .active, sizeClass == .regular else { return }
            sidebarHidden = new == .detailOnly
        })
    }

    private struct ShownContent: Equatable {
        let host: HostRef?
        let replaces: Bool
    }

    /// The shown host's state replaces its content here (a host dialling back in keeps what this scene showed).
    private var shownReplacesContent: Bool {
        guard let host = shown else { return false }
        return HostStateModel(host).replacesContent(showedContent: contentHost == host.ref, connection: host.store.connection)
    }

    private struct ShownReport: Equatable {
        let session: HostSession?
        let agents: Set<AgentID>
        let panelTabs: Set<PanelTabID>
        let stores: [ObjectIdentifier]
    }

    private var shownReport: ShownReport {
        let tabs = shownSessionTabs
        return ShownReport(
            session: shownSession, agents: tabs?.agents ?? [], panelTabs: tabs?.panelTabs ?? [],
            stores: hosts.hosts.map { ObjectIdentifier($0.store) })
    }

    /// The agents' and panel tabs shown of the shown session; nil until its workspace said so.
    private var shownSessionTabs: ShownAgentTabs? {
        shownAgents.flatMap { $0.session == sessionIDOnScreen ? $0 : nil }
    }

    /// The session this scene shows while it is in the foreground (#728): its git summary refreshes first.
    private var shownSession: HostSession? {
        guard scenePhase != .background, let host = shown, let id = sessionIDOnScreen, !shownReplacesContent
        else { return nil }
        return HostSession(host: host.ref, session: id)
    }

    /// The session whose tabs the detail shows: the selected one, else the selected project's workspace (#1636).
    private var sessionIDOnScreen: SessionID? { shown.flatMap { scene.sessionIDOnScreen(in: $0.store) } }

    /// The list's binding: a row tap that picks another session begins a session switch (#626, #796) in the setter, before
    /// any body builds the new session's views (an `onChange` runs after them, too late for the transcript made then);
    /// the transcript that first draws the new session's rows ends it.
    private var pickingScene: Binding<ClientSceneState> {
        Binding(get: { scene }, set: { new in
            if let picked = new.selectedSession, picked != scene.selectedSession { SessionSwitchProbe.shared.begin() }
            scene = new
        })
    }

    @ViewBuilder private var sidebar: some View {
        if let host = shown {
            SessionsList(
                host: host, hosts: hosts, icons: app.scopes?.scope(for: host.ref)?.projectIcons, scene: pickingScene,
                device: UIDevice.current.model, besideDetail: sizeClass != .compact, showsState: shownReplacesContent,
                newSession: { openNewSession(in: $0) }, menu: sessionMenu(on: host.ref),
                addProject: { group in
                    if let page = IOSPaletteActions(shell: paletteShell).addProject(on: host.ref, group: group) { openPalette(on: page) }
                },
                spaces: spaces, showError: { actionError = $0 }
            )
                // A host switch starts a fresh list (no search carried over).
                .id(host.ref)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let push = app.push, let banner = push.banner(hosts: hosts) {
                        PushBanner(banner: banner) { sheet = .settings(.notifications) }
                    }
                }
        } else {
            PairHostEmptyState(pair: showPairing, demo: { AppModel.startDemo(on: hosts) })
                .navigationTitle("Sessions")
        }
    }

    /// Beside its detail a space brings back what was open in it; alone, the list stays up (#1582).
    private var restoresSpaces: Bool { sizeClass != .compact }

    /// The shown host's space sheets (#1582); a host switch closes them.
    @ViewBuilder private func spaceSheet(_ sheet: SpacePrompts.Sheet) -> some View {
        if let store = shown?.store {
            switch sheet {
            case .form(let request):
                SpaceFormSheet(request: request, store: store) { created in
                    spaces.saved(request, created: created, in: store, scene: &pickingScene.wrappedValue, restoring: restoresSpaces)
                }
            case .remove(let space):
                RemoveSpaceSheet(space: space, store: store, prompts: spaces) { actionError = $0 }
            }
        }
    }

    /// Nil while the shown host can't take a space: not connected, or an older daemon.
    private var newSpace: (() -> Void)? {
        guard let host = shown, !shownReplacesContent, host.store.supportsSpaces else { return nil }
        return { spaces.sheet = .form(SpaceFormRequest(mode: .create)) }
    }

    @ViewBuilder private var detail: some View {
        // One branch for a session and a project's workspace: selecting one after the other keeps the view.
        if let host = shown, let id = sessionIDOnScreen, let session = host.store.session(id) {
            if shownReplacesContent {
                // Its host isn't connected: no last-known session (the list shows the host's state), unless the store is
                // dialling back in after this scene showed it (`shownReplacesContent`).
                let state = HostStateModel(host)
                ContentUnavailableView(state.title, systemImage: "bolt.horizontal.circle", description: Text(session.name))
                    .emptyStateFill()
                    .accessibilityIdentifier("session.unavailable")
            } else {
                // No `.id`: one workspace and agent surface for every session shown (ADR 0016, #796); its view state is
                // the session's in `memory`.
                SessionWorkspace(
                    session: session, host: host, scope: app.scopes?.scope(for: host.ref), drafts: drafts,
                    testAttachFile: app.testAttachFile, scene: $scene, memory: memory, textOptions: app.previewTextOptions,
                    width: width, reportShown: { shownAgents = $0 },
                    openProjectSettings: { [ref = host.ref, project = session.projectID] in sheet = .settings(nil, .project(ref, project)) })
                    // New Agent and Rename Agent (#1454): the palette's pages.
                    .environment(\.agentPages, AgentPages(
                        new: { [ref = host.ref] in
                            if let page = IOSPaletteActions(shell: paletteShell).newAgent(in: id, region: nil, on: ref) { openPalette(on: page) }
                        },
                        rename: { [ref = host.ref] agent in
                            if let page = IOSPaletteActions(shell: paletteShell).renameAgent(agent, in: id, on: ref) { openPalette(on: page) }
                        }))
                    // The merge queue's line above the composer (#1593).
                    .environment(\.mergeQueueScene, mergeQueueScene(on: host.ref))
                    // The editor's Go to Line button (#1173): the palette on `:`.
                    .environment(\.editorGoToLine, { openGoToLine() })
                    // New Tab (#1428): the palette in its Open… scope.
                    .environment(\.openTabPalette, OpenTabPalette { _ in openTabPalette() })
                    // Fork from Here on a reply (#1084): the palette's Fork page at it.
                    .environment(\.forkFromHere, ForkFromHere { [ref = host.ref] request in openFork(request, on: ref) })
                    // Start Session and Insert Reference on an issue's page (#1617).
                    .environment(\.issueSessions, issueSessions(on: host.ref))
                    // A panel click's own effects (#1424): copy here, open its session, Add Project on its host.
                    .environment(\.panelHostActions, PanelHostActions(
                        show: { [store = host.store] id in scene.show(id, in: store) },
                        addProject: { [ref = host.ref] clone in
                            if let page = IOSPaletteActions(shell: paletteShell).addProject(on: ref, group: nil, clone: clone) { openPalette(on: page) }
                        },
                        // A composer insert (#1425): into this scene's draft of the agent, its tab selected.
                        insert: { [memory, store = host.store] insert, id in
                            memory.surfaces.state(for: insert.agentID).insert(insert)
                            if let session = store.session(id) { scene.select(.agent(insert.agentID), in: session) }
                        },
                        // The panel's settings (#1568): its Configure button and its menu.
                        configure: configurePanel(on: host.store)))
                    .sheet(item: $panelSettings) { model in PanelSettingsSheet(model: model) { panelSettings = nil } }
            }
        } else if let host = shown, let project = scene.selectedProject.flatMap({ host.store.project($0) }) {
            if shownReplacesContent {
                let state = HostStateModel(host)
                ContentUnavailableView(state.title, systemImage: "bolt.horizontal.circle", description: Text(project.name))
                    .emptyStateFill()
                    .accessibilityIdentifier("session.unavailable")
            } else {
                ProjectPageView(project: project, host: host, scene: $scene, mergeQueue: mergeQueueScene(on: host.ref)) { sheet = .settings(nil, .project(host.ref, project.id)) }
                    .id(project.id)
            }
        } else {
            ContentUnavailableView(
                "No session selected", systemImage: "sidebar.left", description: Text("Choose a session in the list."))
                .emptyStateFill()
        }
    }

    /// Where the merge queue's line and page show logs and refusals.
    private func mergeQueueScene(on ref: HostRef) -> MergeQueueScene {
        MergeQueueScene(
            showProject: { paletteShell.showOverview(of: $0, on: ref) }, showLog: { sheet = .mergeQueueLog(ref, $0) }, showError: { actionError = $0 },
            archive: { IOSPaletteActions(shell: paletteShell).archive(session: $0, on: ref) })
    }

    /// Shows a panel tab's settings sheet (#1568); nil from a daemon too old for it.
    private func configurePanel(on store: DaemonStore) -> (@MainActor @Sendable (PanelTabKey) -> Void)? {
        guard store.offersPanelSettings else { return nil }
        return { tab in panelSettings = PanelSettingsSheetModel(store: store, key: tab) }
    }

    /// The shown host's live session ids while it is connected; nil otherwise (a reconnect never drops the selection).
    private var liveSessionIDs: Set<SessionID>? {
        guard let store = shown?.store, case .connected = store.connection else { return nil }
        return Set(store.sidebarSessions.filter { $0.status != .archived }.map(\.id))
    }

    /// The shown host's live sessions and their agents while it is connected: kept view state of the rest drops.
    private var liveSessions: LiveSessions? {
        guard let store = shown?.store, case .connected = store.connection else { return nil }
        return LiveSessions(sessions: store.sidebarSessions.filter { $0.status != .archived })
    }

    private struct LiveSessions: Equatable {
        let sessions: [Session]
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.keys == rhs.keys }
        private var keys: [[String]] { sessions.map { [$0.id.description] + $0.ownedAgents.map(\.id.description) } }
    }

    /// The shown host's projects while it is connected (a removed project's page drops, #892).
    private var liveProjectIDs: Set<ProjectID>? {
        guard let store = shown?.store, case .connected = store.connection else { return nil }
        return Set(store.projects.map(\.id))
    }

    /// The shown host's groups while it is connected (collapse keys of deleted groups drop).
    private var liveGroupIDs: [GroupID]? {
        guard let store = shown?.store, case .connected = store.connection else { return nil }
        return store.sidebar.entries.compactMap { if case .group(let group) = $0 { group.id } else { nil } }
    }

    /// Each registered host's agents while it is connected: what its drafts are pruned to.
    private var liveAgents: [HostRef: Set<AgentID>?] {
        Dictionary(uniqueKeysWithValues: hosts.hosts.map { host in
            (host.ref, HostScope.agentsToKeep(agents: host.store.agentIDs, connection: host.store.connection))
        })
    }

    private var selectedWorkspaceProject: ProjectID? {
        scene.selectedSession.flatMap { shown?.store.workspaceProject(of: $0) }
    }

    private var shownAnchor: ShownSessionAnchor {
        ShownSessionAnchor(selected: scene.selectedSession) { shown?.store.session($0) != nil }
    }

    private var shownProjectAnchor: ShownProjectAnchor? {
        shown.map { ShownProjectAnchor(selected: scene.selectedProject, in: $0.store.sidebar) }
    }

    /// A session being shown is never hidden inside a collapsed group or project, as on the Mac.
    private func expand(_ anchor: ShownSessionAnchor) {
        guard anchor.resolved, let store = shown?.store, let session = anchor.session.flatMap({ store.session($0) }) else { return }
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
            scene.expandGroup(containing: session, in: store.sidebar, projects: store.projects)
        }
    }

    /// Nor a project in a collapsed group (a notification or link opens its workspace); its own sessions stay collapsed.
    private func expand(_ anchor: ShownProjectAnchor?) {
        guard let project = anchor?.project, anchor?.group != nil, let store = shown?.store else { return }
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
            scene.expandGroup(containing: project, in: store.sidebar, projects: store.projects)
        }
    }

    private func restore() {
        guard !restored else { return }
        restored = true
        guard let saved = ClientSceneState(encoded: storedScene) else { return }
        scene = saved.reconciled(withHosts: Set(hosts.hosts.map(\.ref)))
        scene.showFirstHostIfNeeded(among: hosts.hosts.map(\.ref))
        reconcileLive()
    }

    /// Drops a selected session or project, or collapse keys, the connected host no longer has (never while it isn't connected).
    private func reconcileLive() {
        if let ids = liveSessionIDs {
            if let selected = scene.selectedSession, !ids.contains(selected) { scene.selectedSession = nil }
            scene = scene.reconciled(withParents: Array(ids))
        }
        if let groups = liveGroupIDs { scene = scene.reconciled(withGroups: groups) }
        if let store = shown?.store, case .connected = store.connection { scene = scene.reconciled(withProjects: store.projects) }
        // The log goes with its project, as its text does on the host.
        if case .mergeQueueLog(let ref, let request) = sheet, ref == shown?.ref, liveProjectIDs?.contains(request.project) == false { sheet = nil }
        prompts.reconcile(shown: shown?.ref, sessions: liveSessionIDs, projects: liveProjectIDs)
    }

    /// The pairing sheet, over anything else up (Settings closes).
    private func showPairing() {
        if presentAfterPalette(showPairing) { return }
        sheet = nil
        spaces.clear()
        panelSettings = nil
        if pairing == nil { pairing = app.makePairing(hosts: hosts, flavor: flavor) }
    }

    private func runAfterPalette() {
        let next = afterPalette
        afterPalette = nil
        next?()
    }

    /// While the palette's sheet is up: closes it and runs `present` once it is gone (true). Otherwise false.
    private func presentAfterPalette(_ present: @escaping @MainActor () -> Void) -> Bool {
        guard let model = palette?.model, sizeClass != .regular else {
            palette?.model.close()
            return false
        }
        afterPalette = present
        model.close()
        return true
    }

    /// Host button top trailing. Settings: the bottom bar's leading edge at both widths (#977: the sidebar's header
    /// has no room beside the host name; thumb reach; the trailing edge is kept for New Session, #439).
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if let model = HostButtonModel(hosts: hosts, selected: scene.selectedHost ?? .local) {
            ToolbarItem(placement: .topBarTrailing) {
                HostPickerButton(
                    model: model, select: { scene.selectHost($0) }, newSpace: newSpace, pair: showPairing, manage: { sheet = .settings(nil) }
                )
            }
        }
        ToolbarItem(placement: .bottomBar) { settingsButton }
        // #708: beside Settings while the shown host's queue has pools to meter (`BuildQueueSummary.isVisible`).
        if let scope = shownScope, BuildQueueSummary.isVisible(scope.slots.shown) {
            ToolbarItem(placement: .bottomBar) {
                Button("Build Queue", systemImage: "hammer") { sheet = .buildQueue(scope.ref) }
                    .badge(SlotQueueSummary(snapshot: scope.slots.shown).badgeCount)
                    .accessibilityIdentifier("shell.buildQueue")
            }
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        // New Session (#1083) and the palette (#1082) at the trailing edge. ⌘N / ⌘K anywhere: `SceneCommands`.
        ToolbarItem(placement: .bottomBar) {
            Button("New Session", systemImage: "square.and.pencil") { openNewSession(in: nil) }
                .accessibilityIdentifier("shell.newSession")
        }
        ToolbarItem(placement: .bottomBar) {
            Button("Search", systemImage: "magnifyingglass") { togglePalette() }
                .accessibilityIdentifier("shell.palette")
        }
    }

    /// The shown host's scope while it is connected (its queue is only live then).
    private var shownScope: HostScope? {
        guard let host = shown, case .connected = host.store.connection else { return nil }
        return app.scopes?.scope(for: host.ref)
    }

    /// The Build Queue sheet (#708); Show Session closes it on the job's session (through the list's binding, as a row tap).
    @ViewBuilder private func buildQueue(on ref: HostRef) -> some View {
        if let scope = app.scopes?.scope(for: ref) {
            BuildQueueSheet(scope: scope) { session in
                sheet = nil
                // The scene switched hosts under the sheet: never select another host's session (#267).
                guard shown?.ref == ref else { return }
                pickingScene.wrappedValue.show(session, in: scope.connection.store)
            } showSimulator: { session, udid in
                sheet = nil
                guard shown?.ref == ref else { return }
                paletteShell.openSimulator(udid, in: session, on: ref)
            }
            .presentationDetents([.medium, .large])
        } else {
            hostUnavailable
        }
    }

    private var hostUnavailable: some View {
        ContentUnavailableView("Host Unavailable", systemImage: "network.slash", description: Text(SlotJobWindowModel.hostMissingMessage))
            .emptyStateFill()
            .accessibilityIdentifier("slot-job-host-missing")
    }

    private var settingsButton: some View {
        Button("Settings", systemImage: "gearshape") { sheet = .settings(nil) }
            .accessibilityIdentifier("shell.settings")
    }

    // MARK: Palette (#1082)

    /// The sheet's binding: the palette at compact width only. A dismissal (swipe down) closes it; a switch to regular
    /// width (the sheet goes) keeps it, as the panel.
    private var compactPalette: Binding<PalettePresentation?> {
        Binding(get: { sizeClass == .regular ? nil : palette }, set: { new in
            // Through the model: its pending search and suggestion stop, `onClose` clears `palette`.
            if new == nil, sizeClass != .regular { palette?.model.close() }
        })
    }

    /// The New Window session once its host is listed (a new scene's hosts may load after the activity).
    private func showNewWindowTarget() {
        guard let target = newWindowTarget, hosts.hosts.contains(where: { $0.ref == target.host }) else { return }
        newWindowTarget = nil
        scene.selectHost(target.host)
        scene.selectedSession = target.session
    }

    private func openPaletteAfterSheet() {
        let open = paletteAfterSheet
        paletteAfterSheet = nil
        open?()
    }

    /// What the palette's rows and commands act on in this scene.
    private var paletteShell: PaletteShell {
        PaletteShell(
            hosts: hosts, scope: { [scopes = app.scopes] ref in scopes?.scope(for: ref) }, scene: $scene, memory: memory,
            showSpace: { space, store in spaces.show(space, in: store, scene: &pickingScene.wrappedValue, restoring: restoresSpaces) }, width: width,
            openSettings: { section in showSettings(.settings(section.flatMap(IOSSettingsSection.init(rawValue:)))) },
            openSettingsPage: { route in showSettings(.settings(nil, route)) },
            pair: showPairing, openPalette: openPalette(on:), closePalette: { palette?.model.close() },
            showError: { actionError = $0 }, isUITesting: app.isUITesting,
            newSessionDrafts: newSessionDrafts, newAgentDrafts: newAgentDrafts, workItemDrafts: workItemDrafts, drafts: drafts, currentPalette: { palette?.model }, prompts: prompts,
            presentPrompt: { present in if !presentAfterPalette(present) { present() } })
    }

    /// A sessions-list row's long-press items that open the palette (#1084): Rename…, Fork…; Stop and Archive run
    /// directly (#439: Archive asks only when work runs or changes are left).
    private func sessionMenu(on host: HostRef) -> SessionRowMenu {
        let actions = IOSPaletteActions(shell: paletteShell)
        return SessionRowMenu(
            rename: { id in if let page = actions.renameSession(id, on: host) { openPalette(on: page) } },
            mayFork: { actions.mayFork($0, on: host) },
            fork: { id in if let page = actions.forkFromMenu(id, on: host) { openPalette(on: page) } },
            stop: { actions.stopSession($0, on: host) },
            archive: { actions.archive(session: $0, on: host) },
            removeProject: { actions.removeProject($0, on: host) },
            projectSettings: { actions.openProjectSettings(of: $0, on: host) },
            setUpProject: { actions.setUp($0, on: host) })
    }

    /// Settings on `target`, once the palette's sheet is gone (two sheets can't show at once).
    private func showSettings(_ target: Sheet) {
        if !presentAfterPalette({ sheet = target }) { sheet = target }
    }

    /// The browser menu's issue rows (#1617). A title that comes once the scene shows another session, or a sheet or palette
    /// is up, opens nothing.
    private func issueSessions(on ref: HostRef) -> IssueSessions {
        IssueSessions(
            open: { offer, session in
                switch offer {
                case .show(_, let id): paletteShell.show(id, on: ref)
                case .start(let item):
                    guard let previews = app.scopes?.scope(for: ref)?.linkPreviews else { return }
                    workItemStarter.start(item, pageTitle: WorkItemStarter.pageTitle(of: item, in: session), previews: previews) { title in
                        let busy = sheet != nil || palette != nil || spaces.sheet != nil || panelSettings != nil
                        guard !busy, shown?.ref == ref, scene.shows(session), let page = IOSNewSession.issuePage(
                            shell: paletteShell, item: item, title: title, tabProject: session.projectID, on: ref) else { return }
                        openPalette(on: page)
                    }
                }
            },
            insertReference: { item, session in
                guard let agent = session.defaultAgent?.id else { return }
                let text = WorkItemReference.appended(item, to: drafts.text(for: agent, on: ref, scene: scene))
                drafts.seed(text, for: agent, on: ref, scene: $scene)
                let shell = paletteShell
                if let host = shell.connection(ref) { shell.workspace(session, on: host).showAgent(agent) }
            },
            prepare: { item in
                guard let previews = app.scopes?.scope(for: ref)?.linkPreviews else { return }
                await workItemStarter.prepare(item, previews: previews)
            })
    }

    private func openFork(_ request: ForkRequest, on host: HostRef) {
        guard let page = IOSPaletteActions(shell: paletteShell).forkPage(for: request, on: host) else { return }
        openPalette(on: page)
    }

    /// A palette that starts on `page` (backing out of it closes it); one up closes first.
    private func openPalette(on page: PalettePage) {
        guard pairing == nil else { return }
        palette?.model.close()
        sheet = nil
        spaces.clear()
        let host = shown
        let ref = host?.ref ?? .local
        let model = PaletteModel(
            plugins: [], context: PaletteContext(windowHost: ref, hosts: [PaletteHost(ref: ref, name: host?.name ?? "")]), page: page)
        model.projectIcons = paletteShell.projectIconCaches
        present(model)
    }

    private var commandTarget: IOSCommandTarget {
        let shown = shown.flatMap { host in sessionIDOnScreen.map { HostSession(host: host.ref, session: $0) } }
        return IOSCommandTarget(
            shell: paletteShell, shown: shown, togglePalette: togglePalette, newSession: { openNewSession(in: nil) },
            goToLine: { openGoToLine() }, openTab: { openTabPalette() })
    }

    /// ✎, ⌘N or a project header's `+` (#1083): the palette on New Session (on `project` when named) for the shown host.
    /// A palette up already pushes the page (never a second palette); nothing opens without a connected host with a project.
    private func openNewSession(in project: ProjectID?) {
        guard pairing == nil, let host = shown?.ref,
              let page = IOSNewSession.page(shell: paletteShell, requested: project, on: host) else { return }
        if let model = palette?.model {
            model.pushPage(page)
            return
        }
        // Over Settings: that sheet goes first (two can't show at once).
        if sheet != nil || spaces.sheet != nil {
            paletteAfterSheet = { openNewSession(in: project) }
            sheet = nil
            spaces.clear()
            return
        }
        let model = PaletteModel(
            plugins: [], context: PaletteContext(windowHost: host, hosts: [PaletteHost(ref: host, name: shown?.name ?? "")]), page: page)
        model.projectIcons = paletteShell.projectIconCaches
        present(model)
    }

    /// The hosts' stores and (while connected) projects: what New Session's drafts are kept for.
    private var draftHosts: [HostRef: NewSessionDrafts.Live] {
        Dictionary(uniqueKeysWithValues: hosts.hosts.map { host in
            let store = host.store
            let connected = if case .connected = store.connection { true } else { false }
            return (host.ref, NewSessionDrafts.Live(source: store, projects: connected ? Set(store.projects.map(\.id)) : nil))
        })
    }

    private var draftHostsKey: [String] {
        hosts.hosts.map { host in
            let projects = if case .connected = host.store.connection { host.store.projects.map(\.id.description).joined(separator: ",") } else { "?" }
            return "\(host.ref.rawValue)|\(ObjectIdentifier(host.store))|\(projects)"
        }
    }

    /// Go to Line (#1173: ⌘L, the editor's keyboard button): the palette on `:` over the shown editor; one up already
    /// switches to it.
    private func openGoToLine() {
        if let model = palette?.model {
            model.query = ":"
            return
        }
        guard !hosts.hosts.isEmpty, pairing == nil, sheet == nil, spaces.sheet == nil else { return }
        let model = PaletteLauncher.model(shell: paletteShell, target: commandTarget)
        model.query = ":"
        present(model)
    }

    /// New Tab (#1428): a palette in the Open… scope (one up closes first).
    private func openTabPalette() {
        guard !hosts.hosts.isEmpty, pairing == nil, sheet == nil, spaces.sheet == nil else { return }
        palette?.model.close()
        present(PaletteLauncher.model(shell: paletteShell, target: commandTarget, scope: OpenPalettePlugin.scope.id))
    }

    /// ⌘K or the button: opens the palette; up already, ⌘K lists the selected row's actions (none: it closes).
    private func togglePalette() {
        if let model = palette?.model {
            if !model.handle(.commandK) { model.close() }
            return
        }
        // Pairing is under way: it keeps the screen. Over Settings: that sheet goes first (two can't show at once).
        guard !hosts.hosts.isEmpty, pairing == nil else { return }
        if sheet != nil || spaces.sheet != nil {
            paletteAfterSheet = { togglePalette() }
            sheet = nil
            spaces.clear()
            return
        }
        present(PaletteLauncher.model(shell: paletteShell, target: commandTarget))
    }

    private func present(_ model: PaletteModel) {
        let presentation = PalettePresentation(model: model)
        model.onClose = { [weak presentation] in
            if palette === presentation { palette = nil }
        }
        palette = presentation
    }
}

/// No host paired yet: pairing is the only thing to do.
struct PairHostEmptyState: View {
    let pair: () -> Void
    /// Opens the demo (#485): a made-up host, for trying the app (and App Review) with no host to pair.
    let demo: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Pair a Host", systemImage: "macbook.and.iphone")
        } description: {
            Text("Sessions from the hosts you pair show up here.")
        } actions: {
            Button("Pair a Host", systemImage: "qrcode.viewfinder", action: pair)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("sessions.pair")
            Button("See a Demo", systemImage: "play.circle", action: demo)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("sessions.demo")
        }
        .emptyStateFill()
        // A container of its own: the id would otherwise replace the Pair button's.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sessions.empty")
    }
}

#if DEBUG
/// `-UITesting` only: flips the windows' horizontal size class, so a UI test on an iPhone drives the live
/// compact <-> regular switch a foldable or an iPad split makes.
private struct DebugSizeClassButton: View {
    var body: some View {
        Button("Toggle Size Class", systemImage: "rectangle.split.2x1") {
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            for window in windows {
                // Reading an override that isn't set asserts: ask whether there is one.
                if window.traitOverrides.contains(UITraitHorizontalSizeClass.self) {
                    window.traitOverrides.remove(UITraitHorizontalSizeClass.self)
                } else {
                    window.traitOverrides.horizontalSizeClass = .regular
                }
            }
        }
        .accessibilityIdentifier("debug.sizeClass")
    }
}
#endif
