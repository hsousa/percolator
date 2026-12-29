import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What the menu commands can do in a window. The focused value is the window's `SceneModel` (a reference type, so it
/// doesn't change every body evaluation); `SessionCommands` builds this on demand, and each action resolves the
/// selected session when it runs.
@MainActor
struct SceneActions {
    let scene: SceneModel
    let store: DaemonStore
    /// The window shows a remote host (its localhost URLs aren't this Mac's).
    var isRemote = false
    /// Hands a URL to this Mac's default browser (the app's: never under UI tests).
    var openExternally: @MainActor (URL) -> Void = { _ in }
    /// Copy Page URL's pasteboard for a daemon-toolbar tab (tests pass a named one).
    var pasteboard: NSPasteboard = .general
    /// Each preview tab's language and wrap (#1172, the app's); nil: View ▸ Wrap Lines is off.
    var previewTextOptions: PreviewTextOptions?
    /// The host's panel tab models (#1419); nil: Search Panel is off.
    var panelTabs: PanelTabModelRegistry?

    /// The host's link cards (#1617: an issue's title); nil: no session starts from an issue.
    var linkPreviews: LinkPreviewCache?

    /// The sidebar lists the host's spaces (#1581): not while a disconnected host's state is in their place.
    var listsSpaces = true

    /// A focus command with nowhere to go.
    var beep: @MainActor () -> Void = { SystemBeep.play() }

    var hasSession: Bool { scene.sessionIDOnScreen(in: store) != nil }

    private var workspace: WorkspaceActions { WorkspaceActions(store: store, scene: scene) }
    private var current: Session? { scene.sessionOnScreen(in: store) }

    /// ⌘N: the window's New Session draft (its project, else the shown session's).
    func newSession() {
        scene.requestNewSession()
    }

    func newTerminal() {
        guard let session = current else { return }
        Task { await workspace.openTerminal(in: session) }
    }

    /// Where ⌘T's Open… aims (#1535); nil: no session.
    var focusedDestination: PaletteDestination? {
        current.map { PaletteDestination(region: scene.focusedRegion(in: $0.id, layout: $0.effectiveLayout)) }
    }

    /// ⌘W with `key` as the key window (#1535): the focused region's shown tab; none left there, a workspace's
    /// Overview (never closes), or a sheet up: a beep.
    /// False: no regions there (no session shown, Settings, another window), so the window itself is to close.
    func closeTab(key: NSWindow?) -> Bool {
        guard let session = current, let focus = scene.regionFocus, let window = focus.window else { return false }
        guard key == nil || key === window || key?.sheetParent === window else { return false }
        guard !focus.isBlocked, let surface = scene.focusedSurface(in: session), surface != .overview else {
            beep()
            return true
        }
        workspace.requestClose(surface, in: session)
        return true
    }

    var canReopenTab: Bool { current.map { scene.closedTabs.canReopen(in: $0, closing: scene.closingTabs[$0.id] ?? []) } ?? false }

    func reopenClosedTab() {
        guard let session = current else { return }
        Task { await workspace.reopenClosedTab(in: session) }
    }

    func toggleSidebar() { scene.toggleSidebar() }

    func toggleBottom() {
        guard let session = current else { return }
        let collapsed = !session.effectiveLayout.bottomCollapsed
        Task { await workspace.setCollapsed(.bottom, collapsed, in: session) }
    }

    func toggleSide() {
        guard let session = current else { return }
        let collapsed = !session.effectiveLayout.sideCollapsed
        Task { await workspace.setCollapsed(.side, collapsed, in: session) }
    }

    /// ⌃⌘ + arrow (#1502): the shown tab of the region beside the focused one takes keyboard focus; none there, or a sheet
    /// up: a beep.
    func focusRegion(_ direction: RegionDirection) {
        guard let session = current else { return }
        let layout = session.effectiveLayout
        let from = scene.focusedRegion(in: session.id, layout: layout)
        guard scene.regionFocus?.isBlocked != true, let target = RegionNavigation.neighbour(of: from, direction, in: layout),
              let surface = scene.selection(in: session)[target] else { return beep() }
        scene.select(surface, in: session)
    }

    func openDiff() {
        guard let session = current else { return }
        Task { await workspace.openDiff(in: session) }
    }

    func openFiles() {
        guard let session = current else { return }
        Task { await workspace.openFiles(in: session) }
    }

    /// The agent the Tasks tab shows (the selected one, else the default one), when its provider has background tasks.
    private var tasksAgent: AgentID? {
        guard let session = current,
              let agent = session.tasksAgent(selection: scene.selection(in: session)),
              store.offersTasks(for: agent) else { return nil }
        return agent
    }

    var canOpenTasks: Bool { tasksAgent != nil }

    var canRenameSession: Bool { current.map(RenameSessionModel.canRename) ?? false }

    var canRunSetup: Bool { current.map(store.canRunSetup) ?? false }

    /// Session ▸ Run Setup Again (#1374): a refusal (nothing configured, say) shows in the window's alert.
    func runSetup() {
        guard let id = current?.id else { return }
        let store = store, scene = scene
        Task {
            do { try await store.runSetup(id) } catch { scene.errorMessage = ErrorMessage.text(for: error) }
        }
    }

    /// Opens the palette on the Rename Session step (#867).
    func renameSession() {
        guard let id = current?.id else { return }
        scene.requestRename(id)
    }

    func openTasks() {
        guard let session = current, let agent = tasksAgent else { return }
        Task { await workspace.openTasks(agent: agent, in: session) }
    }

    /// The browser tab with keyboard focus in this window's session, if any: the browser commands are enabled.
    var focusedBrowser: BrowserTabID? {
        guard let session = current, case .browser(let id)? = scene.focusedSurface(in: session) else { return nil }
        return id
    }

    /// The focused browser tab's daemon record.
    private var focusedTab: BrowserTab? {
        guard let id = focusedBrowser else { return nil }
        return current?.browserTabs?.first { $0.id == id }
    }

    /// Session > Open Location: the daemon toolbar's address field.
    func openLocation() {
        if let id = focusedBrowser { scene.requestAddressFocus(id) }
    }

    /// The focused browser tab's find bar; nil: no page there, or a daemon that can't search one.
    var focusedFind: BrowserFindModel? {
        guard let tab = focusedTab, store.supportsBrowserFind, BrowserDaemonTabURL.page(tab) != nil else { return nil }
        return scene.findModel(for: tab.id, store: store)
    }

    /// Edit > Find in a browser tab.
    func findInPage(_ action: EditorFindAction) {
        guard let find = focusedFind else { return }
        switch action {
        case .show: find.show()
        case .next: find.step(back: false)
        case .previous: find.step(back: true)
        case .showReplace, .useSelection: break
        }
    }

    /// Session > Reload Page: a `browser.reload` (refusal -> the window's alert).
    func reloadPage(ignoringCache: Bool = false) {
        guard let id = focusedBrowser else { return }
        let scene = scene
        scene.requestMediaRestart(id)  // a remote media tab's ended video starts again (#317)
        scene.noteOwnNavigation(id)
        Task { [store] in
            do { try await store.browserReload(id, ignoringCache: ignoringCache) } catch { scene.errorMessage = ErrorMessage.text(for: error) }
        }
    }

    /// Session > Copy Page URL: the daemon tab's.
    func copyPageURL() {
        BrowserHostToolbar.copyURL(of: focusedTab, to: pasteboard)
    }

    /// Session > Open Page in Default Browser: enabled for a daemon tab with a URL this Mac can open (never a remote
    /// host's localhost: `BrowserDaemonTabURL.external`).
    var canOpenPageExternally: Bool { BrowserDaemonTabURL.external(focusedTab, isRemote: isRemote) != nil }

    func openPageInDefaultBrowser() {
        if let url = BrowserDaemonTabURL.external(focusedTab, isRemote: isRemote) { openExternally(url) }
    }

    /// Session > Show/Hide Web Inspector (⌥⌘I, #417, #418): the focused tab's (page or inspector focused).
    var webInspectorTitle: String { BrowserInspectorCommand.title(focusedTab) }
    var canToggleWebInspector: Bool { BrowserInspectorCommand.isEnabled(focusedTab, connection: store.connection) }

    func toggleWebInspector() {
        guard canToggleWebInspector, let tab = focusedTab else { return }
        BrowserInspectorCommand.toggle(tab, store: store, scene: scene)
    }

    /// Notes mode in the focused browser (#1646) or simulator tab (#1648), as its toolbar offers it.
    private var focusedNotes: (model: TabNotesModel, offer: PageNotesOffer)? {
        guard let session = current else { return nil }
        if let tab = focusedTab {
            let model = scene.notesModel(for: BrowserTabKey(session: session.id, tab: tab.id), store: store)
            return PageNotesOffer(tab: tab, isSupported: store.supportsBrowserNotes, isActive: model.isActive).map { (model, $0) }
        }
        guard case .simulator(let id)? = scene.focusedSurface(in: session), let tab = SimulatorTab.record(id, in: session) else { return nil }
        let model = scene.notesModel(for: SimulatorTabKey(session: session.id, tab: id), store: store)
        return PageNotesOffer(tab: tab, isSupported: store.supportsSimulatorNotes, isActive: model.isActive).map { (model, $0) }
    }

    func togglePageNotes() {
        guard let (model, offer) = focusedNotes, offer.isEnabled else { return }
        model.toggle()
    }

    /// The focused tab's page as an issue (#1617), with what the toolbar's button does for it.
    private var focusedIssue: (item: WorkItem, actions: WorkItemActions)? {
        guard let id = current?.id, let item = WorkItemActions.item(of: focusedTab, in: store) else { return nil }
        return (item, WorkItemActions(store: store, previews: linkPreviews, scene: scene, session: id))
    }

    func openWorkItemSession() {
        guard let (item, actions) = focusedIssue else { return }
        actions.open(item)
    }

    func insertWorkItemReference() {
        guard let (item, actions) = focusedIssue else { return }
        Task { await actions.insertReference(to: item) }
    }

    func newBrowserTab() {
        guard let session = current else { return }
        let region = BrowserOpening.region(beside: scene.focusedSurface(in: session), in: session.effectiveLayout)
        Task { await workspace.openBrowser(region: region, in: session) }
    }

    /// A simulator tab with no device chosen yet, where the daemon puts it (`SessionLayout.openingRegion`: beside the session's simulator tabs, else side).
    func newSimulatorTab() {
        guard let session = current else { return }
        Task { await workspace.openSimulator(in: session) }
    }

    func cycleTab(_ step: Int) {
        guard let session = current else { return }
        scene.cycleMainTab(step, in: session)
    }

    /// ⌘1–9: the nth live session the sidebar shows (collapsed groups' projects left out), the one the menu item names.
    func switchToSession(at index: Int) {
        let items = scene.quickSwitch
        if items.indices.contains(index) { scene.selectedSessionID = items[index].id }
    }

    /// ⌃1–9 (#1581): the nth space of the strip, the one the menu item names.
    func switchToSpace(at index: Int) {
        let spaces = store.sidebar.spaces
        if spaces.indices.contains(index) { scene.showSpace(spaces[index].id, in: store) }
    }

    /// The shown session's project, or the one whose page shows.
    var currentProject: ProjectID? { current?.projectID ?? scene.selectedProjectID }

    /// Whether a visited selection still exists: a session that is not archived, a project that is listed (#367).
    func isLive(_ selection: SceneSelection) -> Bool { store.isLive(selection) }

    func goBack() { scene.goBack { isLive($0) } }
    func goForward() { scene.goForward { isLive($0) } }
    func cycleSession(_ step: Int) { scene.cycleSession(step) }

    /// What the registry's commands read in this window (enablement, titles, live shortcuts).
    var commandContext: CommandContext {
        var context = CommandContext(
            hasWindow: true, hasSession: hasSession, browserFocused: focusedBrowser != nil,
            canOpenPageExternally: canOpenPageExternally,
            canToggleWebInspector: canToggleWebInspector, webInspectorTitle: webInspectorTitle,
            quickSwitchNames: scene.quickSwitch.map(\.name), canOpenTasks: canOpenTasks,
            canRenameSession: canRenameSession, canGoBack: scene.canGoBack, canGoForward: scene.canGoForward,
            canCycleSessions: scene.canCycleSessions, agentFocused: focusedAgent != nil, editorFocused: focusedEditor != nil,
            previewWraps: previewTextOptions.flatMap { options in
                focusedTextPreview.map { options.wraps(tab: $0.tab.description, path: $0.path) }
            })
        let spaces = store.sidebar.spaces
        if listsSpaces, spaces.count > 1 { context.spaceNames = spaces.map(\.name) }
        context.canRunSetup = canRunSetup
        context.canReopenTab = canReopenTab
        context.sidebarCollapsed = scene.sidebarCollapsed
        if let (item, actions) = focusedIssue {
            context.workItemOffer = actions.offer(for: item)
            context.insertableWorkItem = actions.referenceAgent == nil ? nil : item
        }
        context.pageNotes = focusedNotes?.offer
        context.canFindInPage = focusedFind != nil
        context.panelSearchFocused = focusedPanel?.hasSearch ?? false
        return context
    }

    /// The panel tab that has focus, while it is on screen (its model held by `PanelTabSurface`).
    var focusedPanel: PanelTabModel? {
        guard let session = current, case .panel(let id)? = scene.focusedSurface(in: session) else { return nil }
        return panelTabs?.existing(PanelTabKey(session: session.id, tab: id))
    }

    /// The text preview whose tab has focus and shows its lines (#1172: View ▸ Wrap Lines): its editor view is attached,
    /// so never rendered Markdown, an image, a PDF or a placeholder.
    var focusedTextPreview: (tab: PreviewTabID, path: String)? {
        guard let session = current, case .preview(let id)? = scene.focusedSurface(in: session), focusedEditor != nil,
              let path = session.previewTabs?.first(where: { $0.id == id })?.path
        else { return nil }
        return (id, path)
    }

    /// View ▸ Wrap Lines (#1172): flips the focused text preview's wrap.
    func toggleWrapLines() {
        guard let options = previewTextOptions, let preview = focusedTextPreview else { return }
        let tab = preview.tab.description
        options.setWraps(!options.wraps(tab: tab, path: preview.path), tab: tab, path: preview.path)
    }

    /// The text preview whose tab has focus and shows its editor (#1171: not rendered Markdown, a loading or too-large
    /// file): its editor and file name.
    var focusedEditor: (document: EditorDocument, name: String)? {
        guard let session = current, case .preview(let id)? = scene.focusedSurface(in: session), let document = scene.editors[id],
              document.host != nil,
              let path = session.previewTabs?.first(where: { $0.id == id })?.path else { return nil }
        return (document, FilePreviewPresentation.name(path))
    }

    /// The agent whose tab has focus.
    var focusedAgent: AgentID? {
        guard let session = current, case .agent(let id)? = scene.focusedSurface(in: session) else { return nil }
        return id
    }
}

/// The registry's commands acting on the app and the focused window (`actions` nil: no window is focused).
@MainActor final class MacCommandTarget: AppCommandTarget {
    let app: AppModel
    let actions: SceneActions?
    private let openWindow: OpenWindowAction
    /// Opens the Settings window (the palette's Settings rows).
    let openSettings: @MainActor () -> Void

    init(app: AppModel, actions: SceneActions?, openWindow: OpenWindowAction, openSettings: @escaping @MainActor () -> Void = {}) {
        self.app = app
        self.actions = actions
        self.openWindow = openWindow
        self.openSettings = openSettings
    }

    var context: CommandContext { actions?.commandContext ?? CommandContext() }

    func newSession() { actions?.newSession() }

    /// New Session opens in the palette it was picked from (#866), never a second one.
    func palettePage(forCommand id: String) -> PalettePage? {
        guard id == "new-session", let scene = actions?.scene else { return nil }
        return PaletteLauncher.newSessionPage(NewSessionRequest(project: nil, prompt: ""), app: app, scene: scene, window: nil,
                                              openSettings: openSettings)
    }
    func newWindow() { openWindow(id: "main") }

    func addHost() {
        app.addHostRequest = true
        // No window left to take it: open one (it takes the request once it is active).
        if actions == nil { app.bringWindowToFront { [openWindow] in openWindow(id: "main") } }
    }

    /// While a palette is key no scene is focused: the palette's own panel takes ⌘K (its action list).
    func toggleCommandPalette() {
        guard let actions else { return }
        PaletteLauncher.toggle(app: app, scene: actions.scene, window: NSApp.keyWindow, target: self)
    }

    func searchTranscript() {
        guard let actions, actions.focusedAgent != nil else { return }
        PaletteLauncher.toggle(
            app: app, scene: actions.scene, window: NSApp.keyWindow, target: self, scope: TranscriptsPalettePlugin.agentScope)
    }

    /// ⌘F in a panel tab with a search field (#1419).
    func searchPanel() { actions?.focusedPanel?.focusSearch() }

    /// ⌘L in a text preview (#1171): the palette on `:` (its Go to line row acts on that editor).
    func goToLine() {
        guard let actions, actions.focusedEditor != nil else { return }
        PaletteLauncher.toggle(app: app, scene: actions.scene, window: NSApp.keyWindow, target: self, query: ":")
    }

    /// Edit ▸ Find: the focused editor's find bar (#1171), else the focused page's.
    func find(_ action: EditorFindAction) {
        guard actions?.focusedEditor != nil else { return actions?.findInPage(action) ?? () }
        (actions?.focusedEditor?.document.host as? EditorTextCoordinator)?.find(action)
    }

    func toggleWrapLines() { actions?.toggleWrapLines() }

    func renameSession() { actions?.renameSession() }
    func runSetup() { actions?.runSetup() }

    /// ⌘T (#1535): the focused region's +.
    func openTab() {
        guard let actions, let destination = actions.focusedDestination else { return }
        PaletteLauncher.toggle(
            app: app, scene: actions.scene, window: NSApp.keyWindow, target: self, scope: OpenPalettePlugin.scope.id,
            destination: destination)
    }

    func closeTab() {
        if actions?.closeTab(key: NSApp.keyWindow) != true { closeWindow() }
    }

    /// `performClose` beeps by itself where a window can't close.
    func closeWindow() { NSApp.keyWindow?.performClose(nil) }

    func closeAllWindows() {
        for window in NSApp.windows where window.isVisible && window.styleMask.contains(.closable) { window.performClose(nil) }
    }

    func reopenClosedTab() { actions?.reopenClosedTab() }
    func newTerminal() { actions?.newTerminal() }
    func newBrowserTab() { actions?.newBrowserTab() }
    func newSimulatorTab() { actions?.newSimulatorTab() }
    func openDiff() { actions?.openDiff() }
    func openFiles() { actions?.openFiles() }
    func openTasks() { actions?.openTasks() }
    func openLocation() { actions?.openLocation() }
    func reloadPage() { actions?.reloadPage() }
    func reloadPageFromOrigin() { actions?.reloadPage(ignoringCache: true) }
    func copyPageURL() { actions?.copyPageURL() }
    func openPageInDefaultBrowser() { actions?.openPageInDefaultBrowser() }
    func toggleWebInspector() { actions?.toggleWebInspector() }
    func togglePageNotes() { actions?.togglePageNotes() }
    func openWorkItemSession() { actions?.openWorkItemSession() }
    func insertWorkItemReference() { actions?.insertWorkItemReference() }
    func toggleSidebar() { actions?.toggleSidebar() }
    func toggleBottom() { actions?.toggleBottom() }
    func toggleSide() { actions?.toggleSide() }
    func focusRegion(_ direction: RegionDirection) { actions?.focusRegion(direction) }
    func cycleTab(_ step: Int) { actions?.cycleTab(step) }
    func switchToSession(at index: Int) { actions?.switchToSession(at: index) }
    func switchToSpace(at index: Int) { actions?.switchToSpace(at: index) }
    func goBack() { actions?.goBack() }
    func goForward() { actions?.goForward() }
    func cycleSession(_ step: Int) { actions?.cycleSession(step) }
}

extension FocusedValues {
    /// The focused window's model; nil when no window is focused.
    @Entry var sceneModel: SceneModel?
}
