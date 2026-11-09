import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What the menu commands can do in a window. The focused value is the window's `SceneModel` (a reference type, so it
/// doesn't change every body evaluation); `SessionCommands` builds this on demand, and each action resolves the
/// selected session when it runs.
extension Session {
    /// The "Open Agent in Terminal" commands apply to a rendered agent whose provider can run on the host (#235: the
    /// hand-off launches its binary; `ProviderAvailability.composerBlock`, nil before providers are reported). One already
    /// in a terminal has nothing to open.
    func canOpenAgentInTerminal(providers: [ProviderInfo]) -> Bool {
        guard let agent = agents.first, agent.mode != .terminal else { return false }
        return ProviderAvailability.composerBlock(provider: agent.resolvedProvider, providers: providers) == nil
    }
}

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

    var hasSession: Bool { scene.selectedSessionID != nil }
    var canOpenAgentInTerminal: Bool { current?.canOpenAgentInTerminal(providers: store.providers) ?? false }

    private var workspace: WorkspaceActions { WorkspaceActions(store: store, scene: scene) }
    private var current: Session? { scene.selectedSession(in: store) }

    func newSession() {
        scene.newSessionProject = current?.projectID ?? store.projects.first?.id
    }

    func newTerminal() {
        guard let session = current else { return }
        Task { await workspace.openTerminal(in: session) }
    }

    func openAgentInTerminal() {
        guard let session = current, session.canOpenAgentInTerminal(providers: store.providers), let agent = session.agents.first else { return }
        Task { await workspace.openAgentInTerminal(agent.id, in: session) }
    }

    func toggleBottom() {
        guard let session = current else { return }
        let collapsed = !session.effectiveLayout.bottomCollapsed
        Task { await workspace.setCollapsed(.bottom, collapsed, in: session) }
    }

    func toggleInspector() {
        guard let session = current else { return }
        let collapsed = !session.effectiveLayout.sideCollapsed
        Task { await workspace.setCollapsed(.side, collapsed, in: session) }
    }

    func openDiff() {
        guard let session = current else { return }
        Task { await workspace.openDiff(in: session) }
    }

    func openFiles() {
        guard let session = current else { return }
        Task { await workspace.openFiles(in: session) }
    }

    /// The browser tab with keyboard focus in this window's session, if any: ⌘T then opens a browser tab and the browser
    /// commands are enabled.
    var focusedBrowser: BrowserTabID? {
        guard let session = current, case .browser(let id)? = scene.focusedSurface(in: session) else { return nil }
        return id
    }

    /// That tab's page in this window (WKWebView tabs only: host/media tabs have none, their toolbar is the daemon's).
    var focusedPage: BrowserPage? { focusedBrowser.flatMap { scene.existingBrowserPage($0) } }

    /// The focused browser tab's daemon record.
    private var focusedTab: BrowserTab? {
        guard let id = focusedBrowser else { return nil }
        return current?.browserTabs?.first { $0.id == id }
    }

    /// Session > Open Location: the page's address field, else the daemon toolbar's.
    func openLocation() {
        if let page = focusedPage { return page.focusAddress() }
        if let id = focusedBrowser { scene.requestAddressFocus(id) }
    }

    /// Session > Reload Page: the page, else a `browser.reload` (refusal -> the window's alert).
    func reloadPage() {
        if let page = focusedPage { return page.reload() }
        guard let id = focusedBrowser else { return }
        let scene = scene
        scene.requestMediaRestart(id)  // a remote media tab's ended video starts again (#317)
        Task { [store] in
            do { try await store.browserReload(id) } catch { scene.errorMessage = UserMessage.text(for: error) }
        }
    }

    /// Session > Copy Page URL: the page's original URL, else the daemon tab's.
    func copyPageURL() {
        if let page = focusedPage { return page.copyURL() }
        BrowserHostToolbar.copyURL(of: focusedTab, to: pasteboard)
    }

    /// Session > Open Page in Default Browser: enabled for a WKWebView page, or a daemon tab with a URL this Mac can
    /// open (never a remote host's localhost: `BrowserDaemonTabURL.external`).
    var canOpenPageExternally: Bool { focusedPage != nil || BrowserDaemonTabURL.external(focusedTab, isRemote: isRemote) != nil }

    func openPageInDefaultBrowser() {
        if let page = focusedPage { return page.openInDefaultBrowser() }
        if let url = BrowserDaemonTabURL.external(focusedTab, isRemote: isRemote) { openExternally(url) }
    }

    /// Session > Web Inspector: WebKit's, so WKWebView pages only.
    var canInspectPage: Bool { focusedPage != nil }

    func newBrowserTab() {
        guard let session = current else { return }
        let region = BrowserOpening.region(beside: scene.focusedSurface(in: session), in: session.effectiveLayout)
        Task { await workspace.openBrowser(region: region, in: session) }
    }

    /// A simulator tab with no device chosen yet, where the daemon puts it (side).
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
}

extension FocusedValues {
    /// The focused window's model; nil when no window is focused.
    @Entry var sceneModel: SceneModel?
}
