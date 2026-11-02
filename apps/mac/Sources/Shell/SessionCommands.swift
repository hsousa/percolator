import SwiftUI

struct SessionCommands: Commands {
    let app: AppModel
    let delegate: AppDelegate
    @FocusedValue(\.sceneModel) private var scene
    @Environment(\.openWindow) private var openWindow

    /// Nil when no window is focused. Acts on the host the focused window shows.
    private var actions: SceneActions? {
        scene.map { SceneActions(scene: $0, store: app.shownScope(for: $0.selectedHost).store) }
    }

    /// The menu bar is built at launch whether or not a window is restored: it gives the app a way to open a window
    /// and starts it (daemon, hosts, opened links) once launching finishes, with no window needed. Both are safe to
    /// repeat from a body (the opener isn't observed, `whenLaunched` runs its first work only, outside the body).
    private func prepareLaunch() {
        app.openMainWindow = { [openWindow] in openWindow(id: "main") }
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
            Button("New Terminal") { actions?.newTerminal() }
                .keyboardShortcut("t")
                .disabled(actions?.hasSession != true)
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
