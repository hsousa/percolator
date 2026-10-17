import SwiftUI

struct SessionCommands: Commands {
    @FocusedValue(\.sceneActions) private var actions
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Session…") { actions?.newSession() }
                .keyboardShortcut("n")
                .disabled(actions == nil)
            Button("New Window") { openWindow(id: "main") }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandMenu("Session") {
            Button("New Terminal") { actions?.newTerminal() }
                .keyboardShortcut("t")
                .disabled(actions?.hasSession != true)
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
                Button("Session \(number)") { actions?.switchToRecent(number - 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")))
                    .disabled(actions == nil)
            }
        }
    }
}
