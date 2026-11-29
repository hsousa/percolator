import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UIKit

/// The registry's commands on iOS (#1082): what a scene can run. The rest are `CommandContext.unsupported` (no rows, no
/// key commands). Rename comes with #1084.
@MainActor final class IOSCommandTarget: AppCommandTarget {
    /// Every command iOS runs; New Window only with more than one scene (iPad).
    nonisolated static func supported(multipleScenes: Bool) -> Set<String> {
        let always: Set<String> = ["add-host", "command-palette", "new-session", "new-terminal", "show-diff", "show-files"]
        return multipleScenes ? always.union(["new-window"]) : always
    }

    /// The scene's context: a shown session, the commands iOS can't run marked unsupported.
    nonisolated static func context(hasSession: Bool, multipleScenes: Bool, registry: AppCommandRegistry = .builtIn) -> CommandContext {
        var context = CommandContext(hasWindow: true, hasSession: hasSession)
        context.unsupported = Set(registry.commands.map(\.id)).subtracting(supported(multipleScenes: multipleScenes))
        return context
    }

    private let shell: PaletteShell
    private let shown: HostSession?
    private let palette: @MainActor () -> Void
    private let openNewSession: @MainActor () -> Void

    init(
        shell: PaletteShell, shown: HostSession?, togglePalette: @escaping @MainActor () -> Void,
        newSession: @escaping @MainActor () -> Void
    ) {
        self.shell = shell
        self.shown = shown
        palette = togglePalette
        openNewSession = newSession
    }

    var context: CommandContext {
        Self.context(hasSession: shown != nil, multipleScenes: UIApplication.shared.supportsMultipleScenes)
    }

    func newWindow() { NewSceneRequest.open(nil) }
    func addHost() { shell.pair() }
    func toggleCommandPalette() { palette() }

    /// ⌘N (#1083): the palette on New Session.
    func newSession() { openNewSession() }

    /// New Session picked in the palette opens in it (#1083), never a second one.
    func palettePage(forCommand id: String) -> PalettePage? {
        guard id == "new-session", let host = shell.shownHost?.ref else { return nil }
        return IOSNewSession.page(shell: shell, requested: nil, on: host)
    }

    func newTerminal() { open(.terminal) }
    func openDiff() { open(.diff) }
    func openFiles() { open(.files) }

    private func open(_ kind: NewTabKind) {
        guard let shown else { return }
        shell.openTab(kind, in: shown.session, on: shown.host)
    }

    // Unsupported on iOS (`supported`): never called.
    func renameSession() {}
    func searchTranscript() {}
    func newBrowserTab() {}
    func newSimulatorTab() {}
    func openTasks() {}
    func openLocation() {}
    func reloadPage() {}
    func copyPageURL() {}
    func openPageInDefaultBrowser() {}
    func toggleWebInspector() {}
    func toggleBottom() {}
    func toggleInspector() {}
    func cycleTab(_ step: Int) {}
    func goBack() {}
    func goForward() {}
    func cycleSession(_ step: Int) {}
    func switchToSession(at index: Int) {}
}

/// The focused scene's commands, for the key commands (`SceneCommands`).
struct SceneCommandFocus {
    let context: CommandContext
    let target: IOSCommandTarget
}

extension FocusedValues {
    @Entry var sceneCommands: SceneCommandFocus?
}

/// The registry's File and Session commands as the scene's key commands (#1082): a hardware keyboard runs them, the
/// iPad ⌘-hold overlay and menu bar list them. Enabled per the focused scene's context.
struct SceneCommands: Commands {
    @FocusedValue(\.sceneCommands) private var focus

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            CommandItems(menu: .file, focus: focus)
        }
        CommandMenu("Session") {
            CommandItems(menu: .session, focus: focus)
        }
    }
}

private struct CommandItems: View {
    let menu: AppMenu
    let focus: SceneCommandFocus?

    var body: some View {
        let registry = AppCommandRegistry.builtIn
        // No focused scene: still only what this app runs (the ⌘-hold overlay lists them disabled).
        let context = focus?.context
            ?? IOSCommandTarget.context(hasSession: false, multipleScenes: UIApplication.shared.supportsMultipleScenes)
        // Only what this app can run: an unsupported command is no menu item at all.
        let groups = registry.menu(menu).map { $0.filter { !context.unsupported.contains($0.id) } }.filter { !$0.isEmpty }
        ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
            if index > 0 { Divider() }
            ForEach(group) { command in
                Button(command.title(context)) {
                    if let target = focus?.target { command.run(target) }
                }
                .keyboardShortcut(registry.activeShortcut(for: command, in: context)?.keyboardShortcut)
                .disabled(focus == nil || !command.isAvailable(in: context))
            }
        }
    }
}
