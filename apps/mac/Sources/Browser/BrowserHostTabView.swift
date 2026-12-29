import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A browser tab on This Mac (#323, `BrowserBackend`): the toolbar acts on the daemon tab (`browser.*` requests), the
/// page is `BrowserSurfaceView` over the shared `BrowserTabModel` (`HostScope.browserTabs`, held while shown); a blank
/// tab shows the dev-server empty state over it (`BrowserDaemonEmptyState`).
struct BrowserHostTabView: View {
    let tabID: BrowserTabID
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @State private var lease: SessionLease<BrowserTabModel>?
    @State private var notesFocus = PageNotesFocus()
    @State private var pageSize = CGSize.zero

    /// The overlay explains a failure (unavailable, crashed): the empty state steps aside.
    private var overlayShowsFailure: Bool {
        guard let model = lease?.session else { return false }
        return BrowserHostOverlayContent.of(failure: model.failure, contextID: model.contextID, hadContext: model.hadContext).isFailure
    }

    /// The daemon has the tab's inspector open (#417): docked below the page; nil again (closed, crash, host restart)
    /// collapses the split.
    private var showsInspector: Bool { BrowserInspectorCommand.isOpen(session.browserTabs?.first { $0.id == tabID }) }

    private var notes: TabNotesModel { scene.notesModel(for: BrowserTabKey(session: session.id, tab: tabID), store: host.store) }

    private var find: BrowserFindModel { scene.findModel(for: tabID, store: host.store) }

    var body: some View {
        VStack(spacing: 0) {
            BrowserHostToolbar(tabID: tabID, session: session, scene: scene, host: host)
            Divider()
            BrowserInspectorSplitView(tabID: tabID, showsInspector: showsInspector, splits: host.browserInspectorSplits) {
                ZStack {
                    if let model = lease?.session {
                        BrowserSurfaceHost(
                            model: model, onFocus: focusHandler(),
                            onHistory: { [tabID, session, host, scene] step in
                                BrowserHostToolbar.mouseStep(step, tabID, session: session.id, host: host, scene: scene)
                            },
                            linkItems: { [id = session.id, host, scene] link in
                                WorkItemActions(host: host, scene: scene, session: id).linkItems(for: link)
                            },
                            notes: notes.isActive ? PageNotesInput(model: notes) { notesFocus.message += 1 } : nil,
                            focusRequests: notesFocus.page + find.pageFocusRequests)
                        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { pageSize = $0 })
                        BrowserHostSleepPicture(model: model, store: host.store)
                        BrowserHostOverlay(model: model) { BrowserHostToolbar.reload(tabID, host: host, scene: scene) }
                        BrowserStatusBar(model: model)
                    } else {
                        Color.clear
                    }
                    BrowserDaemonEmptyState(
                        tabID: tabID, session: session, scene: scene, host: host,
                        overlayShowsFailure: overlayShowsFailure)
                    BrowserNotesLayer(
                        model: notes, scene: scene, host: host, geometry: PageNotesGeometry(filling: pageSize), focus: $notesFocus)
                }
            } inspector: {
                BrowserInspectorPane(tabID: tabID, session: session, scene: scene, host: host)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-surface")
        .onAppear {
            notes.setShown(true)
            if lease == nil { lease = SessionLease.acquire(BrowserTabKey(session: session.id, tab: tabID), from: host.browserTabs) }
        }
        .onDisappear {
            notes.setShown(false)
            lease?.release()
            lease = nil
        }
    }

    private func focusHandler() -> @MainActor () -> Void {
        let store = host.store
        let sessionID = session.id
        return scene.browserFocusHandler(tabID) { [weak store] in store?.session(sessionID) }
    }
}

/// The daemon-tab toolbar shared by the browser host views (#323 local, #317 remote): back, forward, reload, the host
/// chip (remote), address field, Open in Default Browser and the ⋯ menu, all `browser.*` requests on the daemon's tab
/// (refusal -> window alert). The Session menu's browser commands act on it through `SceneActions` (statics below,
/// Open Location via `SceneModel.requestAddressFocus`).
struct BrowserHostToolbar: View {
    let tabID: BrowserTabID
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @Environment(AppModel.self) private var app
    /// Follows the tab's URL unless the person edits it (#1230; #931 local paths).
    @State private var address = BrowserAddressField()
    @State private var needsAddressFocus = false
    @State private var confirmingClear = false
    @State private var clearModel = BrowserSiteClearModel()
    @FocusState private var addressFocused: Bool

    private var tab: BrowserTab? { session.browserTabs?.first { $0.id == tabID } }
    private var pageURL: URL? { BrowserDaemonTabURL.page(tab) }
    /// Nil for a remote host's localhost page (this Mac's browser can't reach it).
    private var externalURL: URL? { BrowserDaemonTabURL.external(tab, isRemote: host.ref != .local) }

    private var site: String? { BrowserSiteClear.site(of: tab) }
    private var projectPath: String? { host.store.projects.first { $0.id == session.projectID }?.path }
    /// Same rule as the Settings host panes: no writes while the host reconnects.
    private var hostReadOnly: Bool { HostPaneDisplay.isReconnecting(host.store.connection) }

    var body: some View {
        VStack(spacing: 0) {
            controls
            BrowserFindBar(model: find, isLoading: tab?.loading == true) { focusTab() }
            NoticeStack(
                notices,
                insets: EdgeInsets(top: 0, leading: Spacing.m, bottom: Spacing.s, trailing: Spacing.m), scope: tabID)
        }
        .onAppear {
            address = BrowserAddressField(url: tab?.url)
            needsAddressFocus = BrowserDaemonTabURL.shouldFocusAddress(tab)
        }
        .onChange(of: tab?.url) { _, url in address.follow(url, focused: addressFocused) }
        .onChange(of: scene.browserOwnNavigations[tabID]) { address.discardEdit(url: tab?.url) }
        .onChange(of: scene.browserAddressFocusRequests[tabID]) { addressFocused = true }
        .onChange(of: addressFocused) { _, focused in
            if !focused { address.focusLost() }
            if focused { focusTab() }
        }
        .confirmationDialog(
            site.map(BrowserSiteClear.dialogTitle(site:)) ?? "", isPresented: $confirmingClear, titleVisibility: .visible
        ) {
            Button(BrowserSiteClear.confirmTitle, role: .destructive) { clearSiteData() }
                .accessibilityIdentifier("browser-clear-confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("browser-clear-cancel")
        } message: {
            Text(verbatim: site.map(BrowserSiteClear.dialogMessage(site:)) ?? "")
        }
    }

    /// A field of the toolbar took the keys: this is the window's focused browser.
    private func focusTab() {
        if let current = host.store.session(session.id) { scene.setFocus(.browser(tabID), in: current) }
    }

    private var find: BrowserFindModel { scene.findModel(for: tabID, store: host.store) }
    private var notes: TabNotesModel { scene.notesModel(for: BrowserTabKey(session: session.id, tab: tabID), store: host.store) }
    /// Nil: this host's daemon keeps no page notes.
    private var notesOffer: PageNotesOffer? {
        PageNotesOffer(tab: tab, isSupported: host.store.supportsBrowserNotes, isActive: notes.isActive)
    }

    private var notices: [NoticeItem] {
        let cleared = clearModel.notice.map { NoticeItem($0.card, dismiss: { clearModel.dismissNotice() }) }
        return [cleared, notesNotice].compactMap(\.self)
    }

    private var notesNotice: NoticeItem? {
        notes.notice(in: session, providers: host.store.providers) { agent in
            Task { await WorkspaceActions(store: host.store, scene: scene).openAgentTab(agent, in: session) }
        }
    }

    private func clearSiteData() {
        guard let site, let path = projectPath else { return }
        let store = host.store
        Task { await clearModel.clear(site: site) { try await store.clearBrowserSiteData(project: path, site: site) } }
    }

    private var controls: some View {
        HStack(spacing: Spacing.s) {
            Button("Back", systemImage: "chevron.backward") { Self.step(.back, tabID, host: host, scene: scene) }
                .disabled(tab?.canGoBack != true)
                .accessibilityIdentifier("browser-back")
                .font(BarSymbol.font)
            Button("Forward", systemImage: "chevron.forward") { Self.step(.forward, tabID, host: host, scene: scene) }
                .disabled(tab?.canGoForward != true)
                .accessibilityIdentifier("browser-forward")
                .font(BarSymbol.font)
            Button("Reload", systemImage: "arrow.clockwise") { Self.reload(tabID, host: host, scene: scene) }
                .accessibilityIdentifier("browser-reload")
                .font(BarSymbol.font)
            if let label = BrowserHostChip.label(ref: host.ref, name: host.connection.name) {
                // Whose page this is (#259 / #317): a remote host's tab, its connection's current name.
                Text(label)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .padding(.horizontal, Spacing.s)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .help("Pages load on \(label)")
                    .accessibilityLabel(label)
                    .accessibilityIdentifier("browser-host-chip")
            }
            // No spacing of its own: the two buttons bring theirs, so a hidden one leaves no gap.
            HStack(spacing: 0) {
                TextField("Search or enter URL", text: $address.text, selection: $address.selection)
                    .textFieldStyle(.roundedBorder)
                    .focused($addressFocused)
                    .task {
                        guard needsAddressFocus else { return }
                        needsAddressFocus = false
                        // One turn later (as the composer does): set while the field is first attached, the focus is dropped.
                        guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
                        addressFocused = true
                    }
                    .onSubmit { submitAddress() }
                    .accessibilityIdentifier("browser-url-field")
                WorkItemButton(tab: tab, session: session.id, scene: scene, host: host)
                BrowserServersButton(session: session.id, host: host) { url in
                    Self.open(url, tabID: tabID, host: host, scene: scene)
                }
            }
            if let notesOffer { PageNotesButton(model: notes, count: tab?.noteCount ?? 0, offer: notesOffer, id: "browser-notes-button") }
            Button("Open in Default Browser", systemImage: "safari") { openExternally() }
                .disabled(externalURL == nil)
                .accessibilityIdentifier("browser-open-external")
                .font(BarSymbol.font)
            Menu("More", systemImage: "ellipsis") {
                Button("Copy URL") { copyURL() }
                    .disabled(pageURL == nil)
                    .accessibilityIdentifier("browser-menu-copy")
                Button("Open in Default Browser") { openExternally() }
                    .disabled(externalURL == nil)
                    .accessibilityIdentifier("browser-menu-open")
                if let item = WorkItemActions.item(of: tab, in: host.store) {
                    let actions = WorkItemActions(host: host, scene: scene, session: session.id)
                    Divider()
                    Button(WorkItemReference.menuTitle(for: item)) { Task { await actions.insertReference(to: item) } }
                        .disabled(session.defaultAgent == nil)
                        .accessibilityIdentifier("browser-menu-insert-reference")
                }
                if let notesOffer {
                    Divider()
                    Button(notesOffer.title) { notes.toggle() }
                        .disabled(!notesOffer.isEnabled)
                        .accessibilityIdentifier("browser-menu-notes")
                }
                Divider()
                if host.store.supportsBrowserFind {
                    Button("Find in Page…") { find.show() }
                        .disabled(pageURL == nil)
                        .accessibilityIdentifier("browser-menu-find")
                }
                Button("Reload") { Self.reload(tabID, host: host, scene: scene) }
                    .accessibilityIdentifier("browser-menu-reload")
                Button(BrowserInspectorCommand.title(tab)) {
                    if let tab { BrowserInspectorCommand.toggle(tab, store: host.store, scene: scene) }
                }
                .disabled(!BrowserInspectorCommand.isEnabled(tab, connection: host.store.connection))
                .accessibilityIdentifier("browser-menu-inspector")
                // Toggles, not a Picker: menu items keep their identifiers and the current one shows its checkmark (#263).
                Menu("Appearance") {
                    ForEach(BrowserAppearanceChoice.allCases) { choice in
                        Toggle(choice.label, isOn: Binding(
                            get: { BrowserAppearanceChoice(tab?.appearance) == choice },
                            set: { _ in perform { [tabID] store in try await store.setBrowserAppearance(tab: tabID, appearance: choice.stored) } }
                        ))
                        .accessibilityIdentifier(choice.accessibilityIdentifier)
                        if choice == .system { Divider() }
                    }
                }
                .accessibilityIdentifier("browser-menu-appearance")
                if host.store.supportsBrowserSleep {
                    Toggle(BrowserSleepSetting.keepAwakeTitle, isOn: Binding(
                        get: { tab?.keepAwake == true },
                        set: { on in perform { [tabID] store in try await store.setBrowserKeepAwake(tab: tabID, keepAwake: on) } }
                    ))
                    .accessibilityIdentifier("browser-menu-keep-awake")
                }
                Divider()
                Button(BrowserSiteClear.menuTitle(site: site)) { confirmingClear = true }
                    .disabled(!BrowserSiteClear.isEnabled(
                        site: site, hostReadOnly: hostReadOnly, isClearing: clearModel.isClearing, hasProject: projectPath != nil))
                    .accessibilityIdentifier("browser-menu-clear")
                Divider()
                Button("Close Tab") {
                    WorkspaceActions(store: host.store, scene: scene).requestClose(.browser(tabID), in: session)
                }
                .accessibilityIdentifier("browser-menu-close")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityIdentifier("browser-menu")
            .font(BarSymbol.font)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.xs)
    }

    /// A daemon request; its refusal shows in the window's alert.
    private func perform(_ request: @escaping @MainActor (DaemonStore) async throws -> Void) {
        Self.perform(request, host: host, scene: scene)
    }

    private static func perform(_ request: @escaping @MainActor (DaemonStore) async throws -> Void, host: HostScope, scene: SceneModel) {
        let store = host.store
        Task {
            do { try await request(store) } catch { scene.errorMessage = ErrorMessage.text(for: error) }
        }
    }

    /// A mouse's back/forward button over the page (#374): `step` only when the tab (live, from the store) has history
    /// that way, as the disabled toolbar button would (a request would still take the tab from a driving agent).
    static func mouseStep(_ step: BrowserHistoryStep, _ tabID: BrowserTabID, session: SessionID, host: HostScope, scene: SceneModel) {
        let tab = host.store.session(session)?.browserTabs?.first { $0.id == tabID }
        guard step.isPossible(in: tab) else { return }
        Self.step(step, tabID, host: host, scene: scene)
    }

    /// Back/Forward requests (toolbar buttons, `mouseStep`).
    static func step(_ step: BrowserHistoryStep, _ tabID: BrowserTabID, host: HostScope, scene: SceneModel) {
        scene.noteOwnNavigation(tabID)
        perform({ store in
            switch step {
            case .back: try await store.browserBack(tabID)
            case .forward: try await store.browserForward(tabID)
            }
        }, host: host, scene: scene)
    }

    /// Also restarts a remote media tab's ended video (`.ended(.tabGone)` after the host dropped its page, a failure).
    static func reload(_ tabID: BrowserTabID, host: HostScope, scene: SceneModel) {
        scene.requestMediaRestart(tabID)
        scene.noteOwnNavigation(tabID)
        perform({ store in try await store.browserReload(tabID) }, host: host, scene: scene)
    }

    /// A dev server picked: the daemon tab navigates to it (on a remote host, to that host's port).
    static func open(_ url: URL, tabID: BrowserTabID, host: HostScope, scene: SceneModel) {
        perform({ store in try await store.navigateBrowser(tabID, to: url.absoluteString) }, host: host, scene: scene)
    }

    /// A web address navigates to its normalized URL; a local file path (#931) is the daemon's to resolve, kept as typed
    /// until the tab reports its `file://` URL.
    private func submitAddress() {
        switch BrowserURL.address(address.text) {
        case .web(let url):
            address.submitted(url.absoluteString, isPath: false)
            perform { [tabID] store in try await store.navigateBrowser(tabID, to: url.absoluteString) }
        case .file(let path):
            address.submitted(path, isPath: true)
            perform { [tabID] store in try await store.navigateBrowser(tabID, toPath: path) }
        case nil:
            SystemBeep.play()
        }
    }

    private func copyURL() { Self.copyURL(of: tab) }

    /// Never under UI tests (the page belongs to the test).
    private func openExternally() {
        guard let url = externalURL, !app.options.isUITesting else { return }
        NSWorkspace.shared.open(url)
    }

    /// The tab's URL (as the daemon keeps it) to `pasteboard`; nothing for a blank tab.
    static func copyURL(of tab: BrowserTab?, to pasteboard: NSPasteboard = .general) {
        guard let url = BrowserDaemonTabURL.page(tab) else { return }
        pasteboard.clearContents()
        pasteboard.setString(url.absoluteString, forType: .string)
    }
}

/// The toolbar's Dev Servers button, there only while the session has a server running. A leaf view: it follows the
/// session's `PortsSession` as long as the toolbar shows, and a ports push re-runs only this view.
struct BrowserServersButton: View {
    let session: SessionID
    let host: HostScope
    let open: (URL) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ports: SessionLease<PortsSession>?
    @State private var showsServers = false
    /// Follows `isWanted` in an animated update, so the address field moves with the button.
    @State private var shown = false

    /// An open popover keeps its button when the last server stops: it says so instead of vanishing.
    private var isWanted: Bool { showsServers || ports?.session.servers.isEmpty == false }

    var body: some View {
        HStack(spacing: 0) {
            if shown { button.transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.9))) }
        }
        .onAppear { BrowserPortsFollow.update(&ports, follows: true) { SessionLease.acquire(session, from: host.portsSessions) } }
        .onDisappear { BrowserPortsFollow.release(&ports) }
        .onChange(of: isWanted, initial: true) { _, wanted in
            withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { shown = wanted }
        }
    }

    private var button: some View {
        Button("Dev Servers", systemImage: "server.rack") { showsServers = true }
            .font(BarSymbol.font)
            .help("Dev servers")
            .accessibilityIdentifier("browser-servers-button")
            .popover(isPresented: $showsServers, arrowEdge: .bottom) {
                BrowserServersPopover(ports: ports?.session) { url in
                    showsServers = false
                    open(url)
                }
            }
            .padding(.leading, Spacing.s)
    }
}

/// What the overlay shows over the surface (pure: `BrowserHostOverlayTests`).
enum BrowserHostOverlayContent: Equatable {
    /// The page shows: nothing over it.
    case none
    /// No page yet.
    case loading
    /// The page went away after one showed (crash, host lost): Reload.
    case blank
    /// The daemon refused (no host app, fused, tab gone).
    case unavailable(ProtocolError)

    static func of(failure: ProtocolError?, contextID: UInt32?, hadContext: Bool) -> BrowserHostOverlayContent {
        if let failure { return .unavailable(failure) }
        guard contextID == nil else { return .none }
        return hadContext ? .blank : .loading
    }

    /// Unavailable or blank (a page that went away): the overlay explains, the dev-server empty state stays away.
    var isFailure: Bool {
        switch self {
        case .unavailable, .blank: true
        case .none, .loading: false
        }
    }

    /// The agent chip shows while an agent drove the tab last and no person took it over.
    static func showsAgentChip(_ tab: BrowserTab?) -> Bool { tab?.agentActive == true }
}

/// Over the surface: loading (no page yet), blank (the page went away: crash, host lost; Reload), unavailable (the
/// daemon refused: no host app, fused), and the agent chip. A leaf view: model changes never re-run the tab body.
private struct BrowserHostOverlay: View {
    let model: BrowserTabModel
    let onReload: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            switch BrowserHostOverlayContent.of(failure: model.failure, contextID: model.contextID, hadContext: model.hadContext) {
            case .unavailable(let failure):
                ContentUnavailableView {
                    Label("Browser Unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(ErrorMessage.text(for: failure))
                }
                .emptyStateFill()
                .background(Color(nsColor: .textBackgroundColor))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("browser-host-unavailable")
            case .blank:
                ContentUnavailableView {
                    Label("This Page Isn't Showing", systemImage: "rectangle.dashed")
                } actions: {
                    Button("Reload", action: onReload).accessibilityIdentifier("browser-host-reload")
                }
                .emptyStateFill()
                .background(Color(nsColor: .textBackgroundColor))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("browser-host-blank")
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("browser-host-loading")
            case .none:
                EmptyView()
            }
            if BrowserHostOverlayContent.showsAgentChip(model.tab) {
                Text("An agent is driving this page")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, Spacing.s)
                    .padding(.vertical, 2)
                    .background(.regularMaterial, in: Capsule())
                    .padding(Spacing.s)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("browser-host-agent")
            }
        }
    }
}

/// The woken tab's last view under the overlay (#1666). A leaf view, like the overlay.
private struct BrowserHostSleepPicture: View {
    let model: BrowserTabModel
    let store: DaemonStore

    var body: some View {
        BrowserSleepPicture(
            tabID: model.key.tab, tab: model.tab, store: store, pageShows: model.contextID != nil,
            failed: BrowserHostOverlayContent.of(failure: model.failure, contextID: model.contextID, hadContext: model.hadContext).isFailure,
            fits: false)
    }
}

/// The hovered link's URL in the page's bottom left corner, as a browser's status bar. A leaf view, like the overlay.
private struct BrowserStatusBar: View {
    let model: BrowserTabModel

    var body: some View {
        if let url = model.statusURL {
            Text(verbatim: url)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, Spacing.s)
                .padding(.vertical, 2)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                .padding(Spacing.xs)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .allowsHitTesting(false)
                .accessibilityIdentifier("browser-status")
        }
    }
}

/// The empty tab's dev servers (#320), over the page surface (local and remote alike) while the daemon tab has nothing
/// loaded. Leases the session's `PortsSession` while it is on screen and gives it back when it goes.
struct BrowserDaemonEmptyState: View {
    let tabID: BrowserTabID
    let session: Session
    let scene: SceneModel
    let host: HostScope
    /// The page overlay is showing a failure: nothing here (`BrowserDaemonTabURL.showsEmptyState`).
    var overlayShowsFailure = false

    var body: some View {
        if BrowserDaemonTabURL.showsEmptyState(session.browserTabs?.first { $0.id == tabID }, overlayShowsFailure: overlayShowsFailure) {
            BrowserEmptyStateLeased(session: session.id, host: host) { url in
                BrowserHostToolbar.open(url, tabID: tabID, host: host, scene: scene)
            }
        }
    }
}

/// `BrowserEmptyState` holding the `PortsSession` lease for as long as it exists.
struct BrowserEmptyStateLeased: View {
    let session: SessionID
    let host: HostScope
    let open: (URL) -> Void
    @State private var ports: SessionLease<PortsSession>?

    var body: some View {
        BrowserEmptyState(ports: ports?.session, open: open)
            .onAppear { BrowserPortsFollow.update(&ports, follows: true) { SessionLease.acquire(session, from: host.portsSessions) } }
            .onDisappear { BrowserPortsFollow.release(&ports) }
    }
}
