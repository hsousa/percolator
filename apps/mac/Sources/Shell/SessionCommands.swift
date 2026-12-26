import PercolatorClient
import PercolatorUI
import SwiftUI

struct SessionCommands: Commands {
    let app: AppModel
    let delegate: AppDelegate
    @FocusedValue(\.sceneModel) private var scene
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    /// Nil when no window is focused. Acts on the host the focused window shows.
    private var actions: SceneActions? {
        scene.map { SceneActions.make(app: app, scene: $0) }
    }

    private var registry: AppCommandRegistry { .builtIn }

    /// The menu bar is built at launch whether or not a window is restored: it gives the app a way to open a window
    /// and starts it (daemon, hosts, opened links) once launching finishes, with no window needed. Both are safe to
    /// repeat from a body (the opener isn't observed, `whenLaunched` runs its first work only, outside the body).
    private func prepareLaunch() {
        app.openMainWindow = { [openWindow] in openWindow(id: "main") }
        app.setSlotJobOpener { [openWindow] in openWindow(value: $0) }
        delegate.whenLaunched { [app, delegate] in app.launch(delegate: delegate) }
    }

    var body: some Commands {
        // A result builder takes a declaration, not `_ = …` (an expression it would try to build).
        // swiftlint:disable:next redundant_discardable_let
        let _ = prepareLaunch()
        let target = MacCommandTarget(app: app, actions: actions, openWindow: openWindow) { [openSettings] in openSettings() }
        CommandGroup(replacing: .newItem) {
            CommandMenuItems(registry: registry, menu: .file, target: target)
        }
        // The system's Close (⌘W, ⌥⌘W) lives in this group (#1535).
        CommandGroup(replacing: .saveItem) {
            CommandMenuItems(registry: registry, menu: .close, target: target)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Menu("Find") { CommandMenuItems(registry: registry, menu: .find, target: target) }
        }
        CommandGroup(after: .toolbar) {
            CommandMenuItems(registry: registry, menu: .view, target: target)
        }
        CommandMenu("Session") {
            CommandMenuItems(registry: registry, menu: .session, target: target)
        }
    }
}

/// One menu's registry commands, divider between groups: title, live shortcut and enablement from the focused window.
private struct CommandMenuItems: View {
    let registry: AppCommandRegistry
    let menu: AppMenu
    let target: MacCommandTarget

    var body: some View {
        let context = target.context
        ForEach(Array(registry.menu(menu, in: context).enumerated()), id: \.offset) { index, group in
            if index > 0 { Divider() }
            ForEach(group) { command in
                item(command, context: context)
                    .keyboardShortcut(registry.activeShortcut(for: command, in: context)?.keyboardShortcut)
                    .disabled(!command.isAvailable(in: context))
                    .accessibilityIdentifier(command.accessibilityID ?? "menu-command-\(command.id)")
            }
        }
    }

    /// A checkmark command (`isChecked`) is a toggle; any other a button.
    @ViewBuilder
    private func item(_ command: AppCommand, context: CommandContext) -> some View {
        if let isChecked = command.isChecked {
            Toggle(command.title(context), isOn: Binding(get: { isChecked(context) }, set: { _ in command.run(target) }))
        } else {
            Button(command.title(context)) { command.run(target) }
        }
    }
}

extension SceneActions {
    /// `scene`'s actions on the host it shows.
    @MainActor static func make(app: AppModel, scene: SceneModel) -> SceneActions {
        let scope = app.shownScope(for: scene.selectedHost)
        var actions = SceneActions(scene: scene, store: scope.store, isRemote: scope.ref != .local) { [app] url in
            if !app.options.isUITesting { NSWorkspace.shared.open(url) }
        }
        actions.previewTextOptions = app.previewTextOptions
        actions.panelTabs = scope.panelTabs
        actions.linkPreviews = scope.linkPreviews
        actions.listsSpaces = !HostStateModel(scope.connection).replacesContent
        return actions
    }
}
