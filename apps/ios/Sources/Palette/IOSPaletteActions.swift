import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UIKit

/// What the palette's rows and commands act on in one scene (#1082): the shell's selection, view memory and sheets.
/// Built by `ShellView` each time a palette opens; its bindings write the shell's `@State`.
@MainActor struct PaletteShell {
    let hosts: HostsStore
    @Binding var scene: ClientSceneState
    let memory: SceneViewMemory
    /// Read when an action runs: the palette stays up across a size-class switch.
    let width: SceneWidth
    /// Opens the Settings sheet on a section (`IOSSettingsSection` id; nil = the top).
    let openSettings: @MainActor (String?) -> Void
    let pair: @MainActor () -> Void
    /// A refusal outside the workspace (archive, host defaults): the shell's alert.
    let showError: @MainActor (String) -> Void
    let isUITesting: Bool
    /// The scene's New Session drafts, one per host (#1083).
    let newSessionDrafts: NewSessionDrafts
    /// The palette up now, if any (New Session closes it after a create only while it still shows that draft).
    let currentPalette: @MainActor () -> PaletteModel?

    func connection(_ host: HostRef) -> HostConnection? { hosts.hosts.first { $0.ref == host } }

    /// The host the scene shows (`HostButtonModel.shownHost`, the one rule).
    var shownHost: HostConnection? { HostButtonModel.shownHost(in: hosts, selected: scene.selectedHost ?? .local) }

    /// Shows `host` (switching to it), then `session` there; nil when the host or session is gone.
    @discardableResult func show(_ session: SessionID, on host: HostRef) -> (HostConnection, Session)? {
        guard let connection = connection(host), let target = connection.store.session(session) else { return nil }
        scene.selectHost(host)
        // Now, not in the shell's `onChange`: the workspace state an action writes next must be the new host's.
        memory.show(host: host)
        if scene.selectedSession != session { SessionSwitchProbe.shared.begin() }
        scene.selectedSession = session
        return (connection, target)
    }

    /// The workspace actions on `session` (its tab errors show in the workspace's alert).
    func workspace(_ session: Session, on connection: HostConnection) -> WorkspaceActions {
        let state = Bindable(memory.workspace(for: session.id))
        return WorkspaceActions(
            store: connection.store, session: session, isCompact: width.isCompact, scene: $scene,
            lastSecondary: state.lastSecondary, errorMessage: state.errorMessage)
    }

    /// Opens (or shows, when open) a Diff, Files or terminal tab in `session` after showing it.
    func openTab(_ kind: NewTabKind, in session: SessionID, on host: HostRef) {
        guard let (connection, target) = show(session, on: host) else { return }
        let actions = workspace(target, on: connection)
        let layout = target.effectiveLayout
        Task {
            if let surface = kind.surface, layout.region(of: surface) != nil {
                await actions.show(surface)
            } else {
                await actions.open(kind, in: kind.openingRegion(in: layout))
            }
        }
    }
}

/// The scene's width class, read by palette actions when they run.
@MainActor final class SceneWidth {
    var isCompact = true
}

/// The built-in plugins' reads (#1082) from this device's host stores.
@MainActor final class IOSPaletteSource: PaletteSource {
    private let hosts: HostsStore

    init(hosts: HostsStore) {
        self.hosts = hosts
    }

    private func store(_ host: HostRef) -> DaemonStore? { hosts.hosts.first { $0.ref == host }?.store }

    func sessions(on host: HostRef) -> [Session] { store(host)?.sidebarSessions ?? [] }
    func projects(on host: HostRef) -> [Project] { store(host)?.projects ?? [] }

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
}

/// What the built-in plugins' rows do on iOS (#1082). New Window only where the device has more than one scene
/// (iPad); no Finder. New Session pushes its page (#1083); Rename, Fork and Add Project pages come with #1084 (nil:
/// nothing to push).
@MainActor final class IOSPaletteActions: PaletteActions {
    private let shell: PaletteShell

    init(shell: PaletteShell) {
        self.shell = shell
    }

    var capabilities: PaletteCapabilities { IOSPaletteActions.capabilities(multipleScenes: UIApplication.shared.supportsMultipleScenes) }

    /// iPad windows are scenes; an iPhone has one. No Finder; Rename and Add Project pages come with #1084 (until then
    /// their rows aren't offered).
    nonisolated static func capabilities(multipleScenes: Bool) -> PaletteCapabilities {
        multipleScenes ? [.newWindow, .newSession] : [.newSession]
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
    func renameSession(_ session: SessionID, on host: HostRef) -> PalettePage? { nil }
    func canFork(_ session: Session, on host: HostRef) -> Bool { false }
    func forkSession(_ session: SessionID, on host: HostRef) -> PalettePage? { nil }
    func addProject(on host: HostRef) -> PalettePage? { nil }

    /// The project's page (Overview until iOS project settings).
    func openProjectSettings(of project: ProjectID, on host: HostRef) {
        shell.scene.selectHost(host)
        shell.scene.selectedProject = project
    }

    /// Only an idle session archives from here: work running or uncommitted changes are refused with the daemon's
    /// reason (the confirmations come with #439).
    func archive(session: SessionID, on host: HostRef) {
        guard let store = shell.connection(host)?.store else { return }
        let shell = shell
        Task {
            do { _ = try await store.archiveSession(session, force: false, ifIdle: true) } catch {
                shell.showError(ErrorMessage.text(for: error))
            }
        }
    }

    func revokeSpawnPlan(session: SessionID, on host: HostRef) {
        guard let store = shell.connection(host)?.store else { return }
        let shell = shell
        Task {
            do { try await store.revokeSpawnPlan(sessionID: session) } catch { shell.showError(ErrorMessage.text(for: error)) }
        }
    }

    func copy(_ text: String) { UIPasteboard.general.string = text }

    /// Never offered (`capabilities`).
    func revealInFinder(_ path: String) {}

    func openSettings(pane: String) { shell.openSettings(pane) }
    func openHostSettings(_ host: HostRef) { shell.openSettings(IOSSettingsSection.hosts.rawValue) }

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

    /// Files rows open the Files tab (a placeholder until its iOS twin); a preview opens it too.
    func openFile(_ path: String, in session: SessionID, on host: HostRef, reveal: Bool) {
        shell.openTab(.files, in: session, on: host)
    }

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
    case hosts, about

    var pane: PaletteSettingsPane {
        switch self {
        case .hosts: PaletteSettingsPane(id: rawValue, title: String(localized: "Hosts"), symbol: "server.rack", keywords: ["remote", "pair"])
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

    static func model(shell: PaletteShell, target: IOSCommandTarget) -> PaletteModel {
        let connected = shell.hosts.hosts.filter { host in
            if case .connected = host.store.connection { return true }
            return false
        }
        let hosts = connected.map { PaletteHost(ref: $0.ref, name: $0.name) }
        let windowHost = shell.shownHost?.ref ?? .local
        let name = shell.shownHost?.name ?? ""
        let context = PaletteContext(
            windowHost: windowHost,
            hosts: hosts.contains { $0.ref == windowHost } ? hosts : [PaletteHost(ref: windowHost, name: name)] + hosts,
            session: shell.scene.selectedSession)
        let testing = shell.isUITesting
        var recents = testing ? testRecents : PaletteRecents(data: UserDefaults.standard.data(forKey: recentsKey))
        let model = PaletteModel(
            plugins: plugins(shell: shell, target: target), context: context, usage: recents.usage(at: .now), recents: recents.ids)
        model.onUsed = { id in
            recents.record(id, at: .now)
            if testing { testRecents = recents } else { UserDefaults.standard.set(recents.encoded(), forKey: recentsKey) }
        }
        return model
    }

    /// All of the Mac's built-in plugins, Files included (#1082).
    private static func plugins(shell: PaletteShell, target: IOSCommandTarget) -> [any PalettePlugin] {
        let source = IOSPaletteSource(hosts: shell.hosts)
        let actions = IOSPaletteActions(shell: shell)
        return [
            CurrentSessionPalettePlugin(source: source, actions: actions),
            SessionsPalettePlugin(source: source, actions: actions),
            CommandsPalettePlugin(registry: .builtIn, context: target.context, target: target),
            ProjectsPalettePlugin(source: source, actions: actions),
            SettingsPalettePlugin(panes: IOSSettingsSection.allCases.map(\.pane), source: source, actions: actions),
            HostsPalettePlugin(actions: actions),
            FilesPalettePlugin(source: source, actions: actions),
            TranscriptsPalettePlugin(source: source, actions: actions),
        ]
    }
}
