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
            "new-simulator-tab", "new-browser-tab", "show-tasks", "go-to-line", "open-tab", "toggle-page-notes",
        ]
        return multipleScenes ? always.union(["new-window"]) : always
    }

    /// The scene's context: a shown session (renamable or not), the commands iOS can't run marked unsupported.
    nonisolated static func context(
        hasSession: Bool, canRenameSession: Bool = false, canOpenTasks: Bool = false, editorFocused: Bool = false,
        pageNotes: PageNotesOffer? = nil, multipleScenes: Bool, registry: AppCommandRegistry = .builtIn
    ) -> CommandContext {
        var context = CommandContext(
            hasWindow: true, hasSession: hasSession, canOpenTasks: canOpenTasks, canRenameSession: canRenameSession,
            editorFocused: editorFocused)
        context.pageNotes = pageNotes
        context.unsupported = Set(registry.commands.map(\.id)).subtracting(supported(multipleScenes: multipleScenes))
        return context
    }

    private let shell: PaletteShell
    private let shown: HostSession?
    private let palette: @MainActor () -> Void
    private let openNewSession: @MainActor () -> Void
    private let openGoToLine: @MainActor () -> Void
    private let openTabPalette: @MainActor () -> Void

    init(
        shell: PaletteShell, shown: HostSession?, togglePalette: @escaping @MainActor () -> Void,
        newSession: @escaping @MainActor () -> Void, goToLine: @escaping @MainActor () -> Void = {},
        openTab: @escaping @MainActor () -> Void = {}
    ) {
        self.shell = shell
        self.shown = shown
        palette = togglePalette
        openNewSession = newSession
        openGoToLine = goToLine
        openTabPalette = openTab
    }

    /// The shown session's editor (#1173): what Go to Line acts on.
    var activeEditor: SceneViewMemory.ActiveEditor? { shell.memory.activeEditor(in: shown?.session) }

    var context: CommandContext {
        let session = shown.flatMap { shown in shell.connection(shown.host)?.store.session(shown.session) }
        return Self.context(
            hasSession: shown != nil, canRenameSession: session.map(RenameSessionModel.canRename) ?? false,
            canOpenTasks: tasksAgent != nil, editorFocused: activeEditor != nil, pageNotes: frontNotes?.offer,
            multipleScenes: UIApplication.shared.supportsMultipleScenes)
    }

    /// Notes mode of the browser (#1647) or simulator tab (#1648) in front; none while a tab is full screen.
    private var frontNotes: (model: TabNotesModel, offer: PageNotesOffer)? {
        guard let shown, let connection = shell.connection(shown.host), let session = connection.store.session(shown.session),
              shell.memory.workspace(for: session.id).fullScreen == nil,
              let front = shell.workspace(session, on: connection).presentation().frontNoted(simulators: connection.store.supportsSimulatorNotes) else { return nil }
        let (store, notes) = (connection.store, shell.memory.notes)
        switch front {
        case .browser(let id):
            let model = notes.model(for: PercolatorClient.BrowserTabKey(session: session.id, tab: id), store: store)
            return PageNotesOffer(
                tab: session.browserTabs?.first { $0.id == id }, isSupported: store.supportsBrowserNotes, isActive: model.isActive)
                .map { (model, $0) }
        case .simulator(let id):
            let model = notes.model(for: PercolatorClient.SimulatorTabKey(session: session.id, tab: id), store: store)
            return PageNotesOffer(
                tab: session.simulatorTabs?.first { $0.id == id }, isSupported: store.supportsSimulatorNotes, isActive: model.isActive)
                .map { (model, $0) }
        default: return nil
        }
    }

    func togglePageNotes() {
        guard let (model, offer) = frontNotes, offer.isEnabled else { return }
        model.toggle()
    }

    /// The agent Show Tasks opens (#926): the shown session's focused agent, else its selected one, else its default one, while
    /// its provider has background tasks.
    private var tasksAgent: AgentID? {
        guard let shown, let store = shell.connection(shown.host)?.store, let session = store.session(shown.session),
              let agent = session.tasksAgent(selection: shell.scene.selection(in: session), focus: shell.scene.focus(in: session)),
              store.offersTasks(for: agent) else { return nil }
        return agent
    }

    func openTasks() {
        guard let shown, let agent = tasksAgent else { return }
        shell.openTasks(agent: agent, in: shown.session, on: shown.host)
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

    /// ⌘T (#1535): the title menu's New Tab.
    func openTab() { openTabPalette() }
    func newTerminal() { open(.terminal) }
    func openDiff() { open(.diff) }
    func openFiles() { open(.files) }
    func newSimulatorTab() { open(.simulator) }
    func newBrowserTab() { open(.browser) }

    /// The palette on the shown session's Rename page (#1084): the Session menu's key command (not a palette row).
    func renameSession() {
        guard let shown, let page = IOSPaletteActions(shell: shell).renameSession(shown.session, on: shown.host) else { return }
        shell.openPalette(page)
    }

    private func open(_ kind: NewTabKind) {
        guard let shown else { return }
        shell.openTab(kind, in: shown.session, on: shown.host)
    }

    /// ⌘L (#1173): the palette on `:` over the shown editor.
    func goToLine() { openGoToLine() }

    // Unsupported on iOS (`supported`): never called. Run Setup Again is the palette's "This Session" row there.
    func runSetup() {}
    func closeTab() {}
    func closeWindow() {}
    func closeAllWindows() {}
    func reopenClosedTab() {}
    func searchTranscript() {}
    func searchPanel() {}
    func find(_ action: EditorFindAction) {}
    func toggleWrapLines() {}
    func openLocation() {}
    func reloadPage() {}
    func reloadPageFromOrigin() {}
    func copyPageURL() {}
    func openPageInDefaultBrowser() {}
    func toggleWebInspector() {}
    func openWorkItemSession() {}
    func insertWorkItemReference() {}
    func toggleSidebar() {}
    func toggleBottom() {}
    func toggleSide() {}
    func focusRegion(_ direction: RegionDirection) {}
    func cycleTab(_ step: Int) {}
    func goBack() {}
    func goForward() {}
    func cycleSession(_ step: Int) {}
    func switchToSession(at index: Int) {}
    func switchToSpace(at index: Int) {}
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
