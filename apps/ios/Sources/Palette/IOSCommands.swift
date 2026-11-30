import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UIKit

/// The registry's commands on iOS (#1082): what a scene can run. The rest are `CommandContext.unsupported` (no rows, no
/// key commands).
@MainActor final class IOSCommandTarget: AppCommandTarget {
    /// Every command iOS runs; New Window only with more than one scene (iPad).
    nonisolated static func supported(multipleScenes: Bool) -> Set<String> {
        let always: Set<String> = [
            "add-host", "command-palette", "new-session", "new-terminal", "show-diff", "show-files", "rename-session",
            "new-simulator-tab",
        ]
        return multipleScenes ? always.union(["new-window"]) : always
    }

    /// The scene's context: a shown session (renamable or not), the commands iOS can't run marked unsupported.
    nonisolated static func context(
        hasSession: Bool, canRenameSession: Bool = false, multipleScenes: Bool, registry: AppCommandRegistry = .builtIn
    ) -> CommandContext {
        var context = CommandContext(hasWindow: true, hasSession: hasSession, canRenameSession: canRenameSession)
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
        let session = shown.flatMap { shown in shell.connection(shown.host)?.store.session(shown.session) }
        return Self.context(
            hasSession: shown != nil, canRenameSession: session.map(RenameSessionModel.canRename) ?? false,
            multipleScenes: UIApplication.shared.supportsMultipleScenes)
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
    func newSimulatorTab() { open(.simulator) }

    /// The palette on the shown session's Rename page (#1084): the Session menu's key command (not a palette row).
    func renameSession() {
        guard let shown, let page = IOSPaletteActions(shell: shell).renameSession(shown.session, on: shown.host) else { return }
        shell.openPalette(page)
    }

    private func open(_ kind: NewTabKind) {
        guard let shown else { return }
        shell.openTab(kind, in: shown.session, on: shown.host)
    }

    // Unsupported on iOS (`supported`): never called.
    func searchTranscript() {}
    func newBrowserTab() {}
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
