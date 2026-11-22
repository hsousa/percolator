import AppKit
import PercolatorClient
import PercolatorUI

/// Opens a window's palette (#863) with its context: the window's host and session, the connected hosts, the built-in
/// plugins (#865: sessions, the registry's commands #864, projects, settings, hosts, files; under `-UITesting` a stub
/// before them) and this client's recent picks (`PaletteRecents`, kept in the app's defaults; in memory under UI tests).
@MainActor enum PaletteLauncher {
    static let recentsKey = "paletteRecents"
    /// The recents under `-UITesting` (never the developer's defaults).
    private static var testRecents = PaletteRecents()

    /// `target` = the window's commands (its context is read as the palette opens).
    static func toggle(app: AppModel, scene: SceneModel, window: NSWindow?, target: MacCommandTarget) {
        guard let window = window ?? NSApp.keyWindow else { return }
        PalettePresenter.shared.toggle(over: window) {
            let connected = app.scopes.filter { scope in
                if case .connected = scope.store.connection { return true }
                return false
            }
            let hosts = connected.map { PaletteHost(ref: $0.ref, name: $0.connection.name) }
            let windowHost = scene.selectedHost
            let context = PaletteContext(
                windowHost: windowHost,
                hosts: hosts.contains { $0.ref == windowHost } ? hosts : [PaletteHost(ref: windowHost, name: "")] + hosts,
                session: scene.selectedSessionID)
            let testing = app.options.isUITesting
            var recents = testing ? testRecents : PaletteRecents(data: UserDefaults.standard.data(forKey: recentsKey))
            let model = PaletteModel(
                plugins: plugins(app: app, scene: scene, target: target), context: context, usage: recents.usage(at: .now),
                recents: recents.ids)
            model.onUsed = { id in
                recents.record(id, at: .now)
                if testing { testRecents = recents } else { UserDefaults.standard.set(recents.encoded(), forKey: recentsKey) }
            }
            return model
        }
    }

    private static func plugins(app: AppModel, scene: SceneModel, target: MacCommandTarget) -> [any PalettePlugin] {
        let source = MacPaletteSource(app: app)
        let actions = MacPaletteActions(app: app, scene: scene, openSettings: target.openSettings)
        let builtIn: [any PalettePlugin] = [
            SessionsPalettePlugin(source: source, actions: actions),
            CommandsPalettePlugin(registry: .builtIn, context: target.context, target: target),
            ProjectsPalettePlugin(source: source, actions: actions),
            SettingsPalettePlugin(panes: SettingsTab.palettePanes.map(\.pane), source: source, actions: actions),
            HostsPalettePlugin(actions: actions),
            FilesPalettePlugin(source: source, actions: actions),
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
