import SwiftUI

struct SessionCommands: Commands {
    let app: AppModel
    @FocusedValue(\.sceneModel) private var scene
    @Environment(\.openWindow) private var openWindow

    /// Nil when no window is focused.
    private var actions: SceneActions? { scene.map { SceneActions(scene: $0, store: app.store) } }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Session…") { actions?.newSession() }
                .keyboardShortcut("n")
                .disabled(scene == nil)
            Button("New Window") { openWindow(id: "main") }
                .keyboardShortcut("n", modifiers: [.command, .shift])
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
                Button("Session \(number)") { actions?.switchToSession(at: number - 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")))
                    .disabled(scene == nil)
            }
        }
    }
}
