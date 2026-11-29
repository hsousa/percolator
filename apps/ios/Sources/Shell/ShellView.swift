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
    /// Regular width shows the list beside the detail (the person may still hide it); compact ignores it.
    @State private var columns = NavigationSplitViewVisibility.all

    enum Sheet: String, Identifiable {
        case settings
        var id: String { rawValue }
    }

    private var shown: HostConnection? {
        HostButtonModel.shownHost(in: hosts, selected: scene.selectedHost ?? .local)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
                .toolbar { toolbar }
        } detail: {
            detail
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .settings: SettingsSheet(hosts: hosts, flavor: flavor)
            }
        }
        .sheet(item: $pairing) { model in
            PairHostSheet(model: model, flavor: flavor, scanLink: app.scanLink)
        }
        // A `percolator(-dev)://pair` link opened from elsewhere: the pairing sheet confirms it (never pairs by itself).
        .onOpenURL { url in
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
        }
        .onChange(of: liveSessionIDs, initial: true) { reconcileLive() }
        .onChange(of: shown?.ref, initial: true) { _, ref in memory.show(host: ref) }
        .onChange(of: liveSessions, initial: true) { _, live in
            if let live { memory.retain(sessions: live.sessions) }
        }
        .onChange(of: liveGroupIDs, initial: true) { reconcileLive() }
        .onChange(of: liveProjectIDs, initial: true) { reconcileLive() }
        .onChange(of: shownAnchor, initial: true) { _, anchor in expand(anchor) }
        .onChange(of: scene) { _, state in
            guard restored else { return }
            storedScene = state.encoded()
        }
        .onChange(of: liveAgents) { _, live in drafts.prune(live) }
        .onChange(of: scenePhase) { _, phase in if phase != .active { drafts.flush() } }
        // Keyed on the hosts' stores too: a replaced store (new route, re-pairing) starts empty and needs the set again.
        .onChange(of: ShownReport(session: shownSession, stores: hosts.hosts.map { ObjectIdentifier($0.store) }), initial: true) { _, report in
            app.setShown(sceneID, report.session, hosts: hosts)
        }
        .onDisappear { app.setShown(sceneID, nil, hosts: hosts) }
    }

    private struct ShownReport: Equatable {
        let session: HostSession?
        let stores: [ObjectIdentifier]
    }

    /// The session this scene shows while it is in the foreground (#728): its git summary refreshes first.
    private var shownSession: HostSession? {
        guard scenePhase != .background, let host = shown, let id = scene.selectedSession, !HostStateModel(host).replacesContent
        else { return nil }
        return HostSession(host: host.ref, session: id)
    }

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
                device: UIDevice.current.model, besideDetail: sizeClass != .compact
            )
                // A host switch starts a fresh list (no search carried over).
                .id(host.ref)
        } else {
            PairHostEmptyState(pair: showPairing)
                .navigationTitle("Sessions")
        }
    }

    @ViewBuilder private var detail: some View {
        if let host = shown, let id = scene.selectedProject, let project = host.store.projects.first(where: { $0.id == id }) {
            let state = HostStateModel(host)
            if state.replacesContent {
                ContentUnavailableView(state.title, systemImage: "bolt.horizontal.circle", description: Text(project.name))
                    .accessibilityIdentifier("session.unavailable")
            } else {
                ProjectPageView(project: project, host: host, scene: $scene)
                    .id(project.id)
            }
        } else if let host = shown, let id = scene.selectedSession, let session = host.store.session(id) {
            let state = HostStateModel(host)
            if state.replacesContent {
                // Its host isn't connected: never the last-known session (the list shows the host's state).
                ContentUnavailableView(state.title, systemImage: "bolt.horizontal.circle", description: Text(session.name))
                    .accessibilityIdentifier("session.unavailable")
            } else {
                // No `.id`: one workspace and agent surface for every session shown (ADR 0016, #796); its view state is
                // the session's in `memory`.
                SessionWorkspace(
                    session: session, host: host, scope: app.scopes?.scope(for: host.ref), drafts: drafts,
                    testAttachFile: app.testAttachFile, scene: $scene, memory: memory)
            }
        } else {
            ContentUnavailableView(
                "No session selected", systemImage: "sidebar.left", description: Text("Choose a session in the list."))
        }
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
        private var keys: [[String]] { sessions.map { [$0.id.description] + $0.agents.map(\.id.description) } }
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

    private var shownAnchor: ShownSessionAnchor {
        ShownSessionAnchor(selected: scene.selectedSession) { shown?.store.session($0) != nil }
    }

    /// A session being shown is never hidden inside a collapsed group or project, as on the Mac.
    private func expand(_ anchor: ShownSessionAnchor) {
        guard anchor.resolved, let store = shown?.store, let session = anchor.session.flatMap({ store.session($0) }) else { return }
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
            scene.expandGroup(containing: session, in: store.sidebar, projects: store.projects)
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
    }

    /// The pairing sheet, over anything else up (Settings closes).
    private func showPairing() {
        sheet = nil
        if pairing == nil { pairing = app.makePairing(hosts: hosts, flavor: flavor) }
    }

    /// Host button top trailing. Settings: the bottom bar's leading edge at both widths (#977: the sidebar's header
    /// has no room beside the host name; thumb reach; the trailing edge is kept for New Session, #439).
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if let model = HostButtonModel(hosts: hosts, selected: scene.selectedHost ?? .local) {
            ToolbarItem(placement: .topBarTrailing) {
                HostPickerButton(
                    model: model, select: { scene.selectHost($0) }, pair: showPairing, manage: { sheet = .settings }
                )
            }
        }
        ToolbarItem(placement: .bottomBar) { settingsButton }
        ToolbarSpacer(.flexible, placement: .bottomBar)
    }

    private var settingsButton: some View {
        Button("Settings", systemImage: "gearshape") { sheet = .settings }
            .accessibilityIdentifier("shell.settings")
    }
}

/// No host paired yet: pairing is the only thing to do.
struct PairHostEmptyState: View {
    let pair: () -> Void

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
        }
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
