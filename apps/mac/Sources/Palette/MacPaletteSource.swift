import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The built-in plugins' reads (#865) from the app's host stores.
@MainActor final class MacPaletteSource: PaletteSource {
    private let app: AppModel

    init(app: AppModel) {
        self.app = app
    }

    private func store(_ host: HostRef) -> DaemonStore? { app.scope(for: host)?.store }

    func sessions(on host: HostRef) -> [Session] { store(host)?.sessions ?? [] }
    func projects(on host: HostRef) -> [Project] { store(host)?.projects ?? [] }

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

    /// Rename Session's step (#867); nil for a session that can't be renamed (archived, workspace missing).
    static func renamePage(for session: Session, store: DaemonStore) -> PalettePage? {
        guard RenameSessionModel.canRename(session) else { return nil }
        return RenameSessionPage.make(session: session) { params in
            try await store.renameSession(params.sessionID, name: params.name, branch: params.branch)
        }
    }

    /// The project page's Settings (#892).
    func openProjectSettings(of project: ProjectID, on host: HostRef) {
        guard let (scene, _) = workspace(on: host) else { return }
        scene.showProjectPage(project, tab: .settings)
    }

    func archive(session: SessionID, on host: HostRef) {
        guard let (_, actions) = workspace(on: host), let target = app.scope(for: host)?.store.session(session) else { return }
        Task { await actions.requestArchive(target) }
    }

    func revokeSpawnBudget(session: SessionID, on host: HostRef) {
        guard let store = app.scope(for: host)?.store else { return }
        Task {
            do { try await store.revokeSpawnBudget(sessionID: session) } catch {
                workspace(on: host)?.0.errorMessage = ErrorMessage.text(for: error)
            }
        }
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

    func openFile(_ path: String, in session: SessionID, on host: HostRef, reveal: Bool) {
        guard let (scene, actions) = workspace(on: host), let target = app.scope(for: host)?.store.session(session) else { return }
        scene.selectedSessionID = session
        Task {
            if reveal { await actions.revealInFiles(path, in: target) } else { _ = await actions.openPreview(path: path, in: target) }
        }
    }
}

extension SettingsTab {
    /// Shows one host's settings (`HostPaneContainer`), not the app's.
    var isHostPane: Bool { self != .general && self != .hosts }

    /// The Settings window's panes as palette rows, in sidebar order (titles and symbols as `SettingsView` shows them).
    static let palettePanes: [(tab: SettingsTab, pane: PaletteSettingsPane)] = [
        (.general, PaletteSettingsPane(id: "general", title: String(localized: "General"), symbol: "gearshape", keywords: ["appearance"])),
        (.hosts, PaletteSettingsPane(id: "hosts", title: String(localized: "Hosts"), symbol: "desktopcomputer", keywords: ["remote", "pair"])),
        (.agents, PaletteSettingsPane(id: "agents", title: String(localized: "Agents"), symbol: "cpu", keywords: ["cli", "model", "provider"])),
        (.accounts, PaletteSettingsPane(id: "accounts", title: String(localized: "Accounts"), symbol: "person.2", keywords: ["login", "usage"])),
        (.devices, PaletteSettingsPane(id: "devices", title: String(localized: "Devices"), symbol: "iphone.and.arrow.forward", keywords: ["iphone"])),
        (.remoteAccess, PaletteSettingsPane(
            id: "remote-access", title: String(localized: "Remote access"), symbol: "antenna.radiowaves.left.and.right",
            keywords: ["tailscale", "network"])),
        (.buildQueue, PaletteSettingsPane(id: "build-queue", title: String(localized: "Build queue"), symbol: "hammer", keywords: ["slots", "xcode"])),
        (.sessionNaming, PaletteSettingsPane(id: "session-naming", title: String(localized: "Session naming"), symbol: "textformat", keywords: ["rename"])),
        (.browserSites, PaletteSettingsPane(id: "browser-sites", title: String(localized: "Browser sites"), symbol: "globe", keywords: ["cookies"])),
    ]
}
