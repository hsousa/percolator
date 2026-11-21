import AppKit
import PercolatorClient
import PercolatorUI

/// Opens a window's palette (#863) with its context: the window's host and session, the connected hosts, the built-in
/// plugins (the registry's commands #864; sessions and the rest #865; under `-UITesting` a stub before them).
@MainActor enum PaletteLauncher {
    /// This run's counts of rows used (by item id): ranks a match tier. In memory only.
    private static var usage: [String: Double] = [:]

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
            let model = PaletteModel(plugins: plugins(app: app, scene: scene, target: target), context: context, usage: usage)
            model.onUsed = { usage[$0, default: 0] += 1 }
            return model
        }
    }

    private static func plugins(app: AppModel, scene: SceneModel, target: MacCommandTarget) -> [any PalettePlugin] {
        let commands = CommandsPalettePlugin(registry: .builtIn, context: target.context, target: target)
        return (app.options.isUITesting ? [UITestPalettePlugin(scene: scene)] : []) + [commands]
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
