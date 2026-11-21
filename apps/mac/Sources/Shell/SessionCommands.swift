import PercolatorClient
import SwiftUI

struct SessionCommands: Commands {
    let app: AppModel
    let delegate: AppDelegate
    @FocusedValue(\.sceneModel) private var scene
    @Environment(\.openWindow) private var openWindow

    /// Nil when no window is focused. Acts on the host the focused window shows.
    private var actions: SceneActions? {
        scene.map { scene in
            let scope = app.shownScope(for: scene.selectedHost)
            return SceneActions(scene: scene, store: scope.store, isRemote: scope.ref != .local) { [app] url in
                if !app.options.isUITesting { NSWorkspace.shared.open(url) }
            }
        }
    }

    /// A browser tab has keyboard focus in the focused window.
    private var browserFocused: Bool { actions?.focusedBrowser != nil }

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
        CommandGroup(replacing: .newItem) {
            Button("New Session…") { actions?.newSession() }
                .keyboardShortcut("n")
                .disabled(scene == nil)
            Button("New Window") { openWindow(id: "main") }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Add Host…") {
                app.addHostRequest = true
                // No window left to take it: open one (it takes the request once it is active).
                if scene == nil { app.bringWindowToFront { openWindow(id: "main") } }
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
        }
        CommandMenu("Session") {
            // While a palette is key no scene is focused: the palette's own panel takes ⌘K (its action list).
            Button("Command Palette…") {
                if let scene { PaletteLauncher.toggle(app: app, scene: scene, window: NSApp.keyWindow) }
            }
            .keyboardShortcut("k")
            .disabled(scene == nil)
            .accessibilityIdentifier("menu-command-palette")
            Divider()
            Button("New Terminal") { actions?.newTerminal() }
                .keyboardShortcut(browserFocused ? nil : KeyboardShortcut("t"))
                .disabled(actions?.hasSession != true)
            Button("New Browser Tab") { actions?.newBrowserTab() }
                .keyboardShortcut(browserFocused ? KeyboardShortcut("t") : nil)
                .disabled(actions?.hasSession != true)
            Button("New Simulator Tab") { actions?.newSimulatorTab() }
                .disabled(actions?.hasSession != true)
                .accessibilityIdentifier("menu-new-simulator-tab")
            Button("Open Agent in Terminal") { actions?.openAgentInTerminal() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(actions?.canOpenAgentInTerminal != true)
            Button("Show Diff") { actions?.openDiff() }
                .keyboardShortcut("d")
                .disabled(actions?.hasSession != true)
            Button("Show Files") { actions?.openFiles() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(actions?.hasSession != true)
            Divider()
            Button("Open Location") { actions?.openLocation() }
                .keyboardShortcut("l")
                .disabled(!browserFocused)
            Button("Reload Page") { actions?.reloadPage() }
                .keyboardShortcut("r")
                .disabled(!browserFocused)
            Button("Copy Page URL") { actions?.copyPageURL() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!browserFocused)
            Button("Open Page in Default Browser") { actions?.openPageInDefaultBrowser() }
                .keyboardShortcut("o", modifiers: [.command, .option])
                .disabled(actions?.canOpenPageExternally != true)
            Button(actions?.webInspectorTitle ?? String(localized: "Show Web Inspector")) { actions?.toggleWebInspector() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(actions?.canToggleWebInspector != true)
                .accessibilityIdentifier("menu-web-inspector")
            Divider()
            Button("Toggle Bottom Panel") { actions?.toggleBottom() }
                .keyboardShortcut("j")
                .disabled(actions?.hasSession != true)
            Button("Toggle Inspector") { actions?.toggleInspector() }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(actions?.hasSession != true)
            Divider()
            Button("Next Tab") { actions?.cycleTab(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(actions?.hasSession != true)
            Button("Previous Tab") { actions?.cycleTab(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(actions?.hasSession != true)
            Divider()
            ForEach(1 ... 9, id: \.self) { number in
                let item = scene?.quickSwitch.indices.contains(number - 1) == true ? scene?.quickSwitch[number - 1] : nil
                Button(item?.name ?? "Session \(number)") { actions?.switchToSession(at: number - 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")))
                    .disabled(item == nil)
            }
        }
    }
}
