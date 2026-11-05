import AppKit
import os
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A browser tab (#255): back, forward, reload, the address field, Open in Default Browser and ⋯ over this window's page.
/// Nothing loaded: the empty state (address focused, the session's dev servers, this project's recent pages). A failed
/// load: `BrowserFailureView`. The Dev servers button lists the session's servers at any time (#257).
struct BrowserTabView: View {
    let tabID: BrowserTabID
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @Environment(AppModel.self) private var app
    @State private var page: BrowserPage?
    @State private var address = ""
    @State private var confirmingClear = false
    @State private var needsAddressFocus = false
    /// The session's shared `PortsSession` (`PortsSessionRegistry`) while this tab shows its empty state or the Dev servers
    /// popover (`shouldFollowPorts`): the daemon polls `lsof` only while someone follows, and the last view to release it
    /// stops the daemon's ports stream for the session.
    @State private var ports: SessionLease<PortsSession>?
    @State private var showsServers = false
    @FocusState private var addressFocused: Bool
    private static let log = Logger(subsystem: "com.butitworks.percolator", category: "browser")

    private var tab: BrowserTab? { session.browserTabs?.first { $0.id == tabID } }
    private var siteHost: String? { page?.url?.host() }

    var body: some View {
        VStack(spacing: 0) {
            if let page {
                toolbar(page)
                Divider()
                content(page)
            } else {
                Color.clear
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-surface")
        .onAppear {
            attach()
            followPorts(followsPorts)
        }
        .onDisappear { followPorts(false) }
        .onChange(of: followsPorts) { _, follows in followPorts(follows) }
        .onChange(of: tab) { _, new in page?.follow(new) }
        .onChange(of: page?.url) { _, url in
            if !addressFocused { address = url?.absoluteString ?? tab?.url ?? "" }
        }
        .onChange(of: page?.addressFocusRequests) { addressFocused = true }
        .onChange(of: addressFocused) { _, focused in
            if focused { focusSurface() }
        }
        .confirmationDialog("Clear site data for \(siteHost ?? "this site")?", isPresented: $confirmingClear) {
            Button("Clear Site Data", role: .destructive) { Task { await page?.clearSiteData() } }
        } message: {
            Text("The cookies, storage and caches this site keeps in this host's browser data are removed, and the page reloads.")
        }
    }

    /// Pure: an empty tab (nothing loaded, no URL on the daemon's tab) asks for the address field's focus.
    nonisolated static func shouldFocusAddress(pageURL: URL?, tabURL: String?) -> Bool {
        pageURL == nil && (tabURL?.isEmpty ?? true)
    }

    /// Pure: the session's servers are followed (so the daemon polls) only while they can show: the empty tab lists them,
    /// or the Dev servers popover is open.
    nonisolated static func shouldFollowPorts(isEmpty: Bool, popoverShown: Bool) -> Bool {
        isEmpty || popoverShown
    }

    /// Nothing loaded, no URL on the daemon's tab and no failure: the empty state shows.
    private static func isEmpty(_ page: BrowserPage, tab: BrowserTab?) -> Bool {
        page.url == nil && (tab?.url.isEmpty ?? true) && page.failure == nil
    }

    private var followsPorts: Bool {
        guard let page else { return false }
        return Self.shouldFollowPorts(isEmpty: Self.isEmpty(page, tab: tab), popoverShown: showsServers)
    }

    /// Takes or gives back the session's `PortsSession` lease; idempotent.
    private func followPorts(_ follows: Bool) {
        if follows {
            if ports == nil { ports = SessionLease.acquire(session.id, from: host.portsSessions) }
        } else if let held = ports {
            ports = nil
            held.release()
        }
    }

    /// Makes this tab the window's focused surface.
    private func focusSurface() {
        if let current = host.store.session(session.id) { scene.setFocus(.browser(tabID), in: current) }
    }

    /// Runs on appear, not in `body`: the scene's page cache is observed, and making a page writes to it.
    /// SurfaceBody keys this view by `.id(tabID)`, so showing the tab again (a tab switch, the region hidden then shown)
    /// makes a new view: the page and its history stay (the scene keeps them), but the address restarts from the page's
    /// URL (text typed and not submitted is lost) and an empty tab asks for focus again. `page` is already set only on a
    /// repeated appear of the same view, which then just re-follows the tab.
    private func attach() {
        let isFirstAttach = self.page == nil
        let page = scene.browserPage(for: tabID, make: makePage)
        // Never a closure over this view: it holds the scene, which holds the page, its web view and so the handler.
        let store = host.store
        let sessionID = session.id
        page.webView.onFocus = scene.browserFocusHandler(tabID) { [weak store] in store?.session(sessionID) }
        page.follow(tab)
        self.page = page
        guard isFirstAttach else { return }
        address = page.url?.absoluteString ?? tab?.url ?? ""
        // A new tab (⌘T, New Browser Tab, the side region's button): type straight away. The field isn't in the
        // hierarchy yet (page was nil), so it consumes the request itself when it appears.
        needsAddressFocus = Self.shouldFocusAddress(pageURL: page.url, tabURL: tab?.url)
    }

    private func makePage() -> BrowserPage {
        let store = host.store
        let recents = app.browserRecents
        let ref = host.ref
        let projectID = session.projectID
        let isUITesting = app.options.isUITesting
        let autoForward = host.autoForwarders?.hold(session: session.id)
        return BrowserPage(
            tabID: tabID,
            dataStore: host.browserDataStore,
            // A remote host's localhost is reached through its forwards (#259); the page holds its own leases, and its
            // session's discovered ports stay forwarded while it lives (#278: released with the page's forwarding).
            forwarding: host.portForwards.map { TabForwarding(forwards: $0, autoForward: autoForward) },
            hostName: BrowserHostChip.pageHostName(ref: ref) { [weak connection = host.connection] in connection?.name ?? "" },
            report: { update in
                Task {
                    do {
                        try await store.updateBrowser(update)
                    } catch let error as ProtocolError where error.code == .notFound {
                        // The tab closed meanwhile: the next session event wins.
                    } catch {
                        Self.log.error("browser update failed: \(error)")
                    }
                }
            },
            visited: { url, title in recents.record(url: url, title: title, host: ref, project: projectID) },
            openExternally: { url in
                // Open in Default Browser (http(s) only, `BrowserPage`) or a clicked link to another app's scheme
                // (`BrowserNavigation`). Under UI tests the page belongs to the test: never open a real browser or app.
                guard !isUITesting else { return }
                NSWorkspace.shared.open(url)
            }
        )
    }

    private func toolbar(_ page: BrowserPage) -> some View {
        HStack(spacing: Spacing.s) {
            Button("Back", systemImage: "chevron.backward") { page.goBack() }
                .disabled(!page.canGoBack)
                .accessibilityIdentifier("browser-back")
            Button("Forward", systemImage: "chevron.forward") { page.goForward() }
                .disabled(!page.canGoForward)
                .accessibilityIdentifier("browser-forward")
            Button(page.isLoading ? "Stop" : "Reload", systemImage: page.isLoading ? "xmark" : "arrow.clockwise") {
                if page.isLoading { page.stop() } else { page.reload() }
            }
            .accessibilityIdentifier("browser-reload")
            if let label = BrowserHostChip.label(ref: host.ref, name: host.connection.name) {
                // Whose localhost this is (#259): a remote host's tab, its connection's current name.
                Text(label)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .padding(.horizontal, Spacing.s)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .help("Pages load from \(label)'s localhost")
                    .accessibilityLabel(label)
                    .accessibilityIdentifier("browser-host-chip")
            }
            TextField("Search or enter URL", text: $address)
                .textFieldStyle(.roundedBorder)
                .focused($addressFocused)
                .task {
                    guard needsAddressFocus else { return }
                    needsAddressFocus = false
                    // One turn later, as the composer does: set while the field is first being attached, the focus
                    // is dropped (the text field isn't in the window yet). A page loaded meanwhile keeps its focus.
                    guard (try? await Task.sleep(for: .milliseconds(100))) != nil, page.url == nil else { return }
                    addressFocused = true
                }
                .onSubmit { submitAddress(page) }
                .accessibilityIdentifier("browser-url-field")
            Button("Dev Servers", systemImage: "server.rack") { showsServers = true }
                .help("Dev servers")
                .accessibilityIdentifier("browser-servers-button")
                .popover(isPresented: $showsServers, arrowEdge: .bottom) {
                    BrowserServersPopover(ports: ports?.session) { url in
                        showsServers = false
                        open(url, in: page)
                    }
                }
            Button("Open in Default Browser", systemImage: "arrow.up.forward.square") { page.openInDefaultBrowser() }
                .disabled(page.url == nil)
                .accessibilityIdentifier("browser-open-external")
            Menu("More", systemImage: "ellipsis") { menuItems(page) }
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityIdentifier("browser-menu")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.xs)
    }

    /// A server or recent page picked: the address shows it and the page loads it.
    private func open(_ url: URL, in page: BrowserPage) {
        address = url.absoluteString
        page.open(url)
    }

    /// Shortcuts live on the Session menu's items (a key equivalent here would fire twice).
    @ViewBuilder
    private func menuItems(_ page: BrowserPage) -> some View {
        Button("Copy URL") { page.copyURL() }
            .disabled(page.url == nil)
            .accessibilityIdentifier("browser-menu-copy")
        Button("Open in Default Browser") { page.openInDefaultBrowser() }
            .disabled(page.url == nil)
            .accessibilityIdentifier("browser-menu-open")
        Divider()
        Button("Reload") { page.reload() }
            .accessibilityIdentifier("browser-menu-reload")
        Toggle("Web Inspector", isOn: Binding(get: { page.isInspectorShown }, set: { _ in page.toggleInspector() }))
            .accessibilityIdentifier("browser-menu-inspector")
        // Toggles, not a Picker: menu items keep their identifiers and the current one shows its checkmark (#263).
        Menu("Appearance") {
            ForEach(BrowserAppearance.allCases) { appearance in
                Toggle(appearance.label, isOn: Binding(get: { page.appearance == appearance }, set: { _ in page.setAppearance(appearance) }))
                    .accessibilityIdentifier(appearance.accessibilityIdentifier)
                if appearance == .system { Divider() }
            }
        }
        .accessibilityIdentifier("browser-menu-appearance")
        Divider()
        Button("Clear Site Data for \(siteHost ?? "This Site")…") { confirmingClear = true }
            .disabled(siteHost == nil)
            .accessibilityIdentifier("browser-menu-clear")
        Divider()
        Button("Close Tab") {
            Task { await WorkspaceActions(store: host.store, scene: scene).close(.browser(tabID), in: session) }
        }
        .accessibilityIdentifier("browser-menu-close")
    }

    @ViewBuilder
    private func content(_ page: BrowserPage) -> some View {
        let isEmpty = Self.isEmpty(page, tab: tab)
        ZStack {
            if case .shown(let snapshot) = page.dragCover {
                // A tab drag: no platform view under the pointer, so the region body takes the drop (#265).
                if isEmpty || page.failure != nil {
                    Color.clear
                } else {
                    BrowserDragCoverView(snapshot: snapshot)
                }
            } else {
                BrowserWebViewHost(container: page.container)
                    .opacity(isEmpty || page.failure != nil ? 0 : 1)
            }
            if let failure = page.failure {
                BrowserFailureView(failure: failure) { page.reload() }
            } else if isEmpty {
                BrowserEmptyState(
                    ports: ports?.session,
                    entries: app.browserRecents.entries(host: host.ref, project: session.projectID)
                ) { url in open(url, in: page) }
            }
        }
        .overlay(alignment: .top) {
            // D1 (#259): the host reconnects while this page is shown; the last rendered page stays under the banner.
            if let message = BrowserHostBanner.message(HostStateModel(host.connection)) {
                Label(message, systemImage: "wifi.slash")
                    .font(.callout)
                    .padding(Spacing.s)
                    .frame(maxWidth: .infinity)
                    .background(.regularMaterial)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("browser-offline-banner")
            }
        }
    }

    private func submitAddress(_ page: BrowserPage) {
        guard let url = BrowserURL.normalize(address) else {
            NSSound.beep()
            return
        }
        address = url.absoluteString
        page.open(url)
    }
}

/// A page's stand-in while a tab drag lasts (#265): its snapshot at its own size from the top-left corner (where the
/// page sits beside a docked inspector), over the page's plain background.
private struct BrowserDragCoverView: View {
    let snapshot: NSImage?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(nsColor: .textBackgroundColor)
            if let snapshot {
                Image(nsImage: snapshot)
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}
