import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A browser tab whose page is the daemon's browser host on this Mac (#323, opt-in `BrowserBackend`): the toolbar acts
/// on the daemon tab (`browser.*` requests), the page is `BrowserSurfaceView` over the shared `BrowserTabModel`
/// (`HostScope.browserTabs`, held while shown). Same ids as `BrowserTabView` where the control is the same.
struct BrowserHostTabView: View {
    let tabID: BrowserTabID
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @State private var lease: SessionLease<BrowserTabModel>?

    var body: some View {
        VStack(spacing: 0) {
            BrowserHostToolbar(tabID: tabID, session: session, scene: scene, host: host)
            Divider()
            ZStack {
                if let model = lease?.session {
                    BrowserSurfaceHost(model: model, onFocus: focusHandler())
                    BrowserHostOverlay(model: model) { BrowserHostToolbar.reload(tabID, host: host, scene: scene) }
                } else {
                    Color.clear
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-surface")
        .onAppear {
            if lease == nil { lease = SessionLease.acquire(BrowserTabKey(session: session.id, tab: tabID), from: host.browserTabs) }
        }
        .onDisappear {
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
    @State private var address = ""
    @State private var needsAddressFocus = false
    @FocusState private var addressFocused: Bool

    private var tab: BrowserTab? { session.browserTabs?.first { $0.id == tabID } }
    private var pageURL: URL? { BrowserDaemonTabURL.page(tab) }
    /// Nil for a remote host's localhost page (this Mac's browser can't reach it).
    private var externalURL: URL? { BrowserDaemonTabURL.external(tab, isRemote: host.ref != .local) }

    var body: some View {
        HStack(spacing: Spacing.s) {
            Button("Back", systemImage: "chevron.backward") { perform { [tabID] store in try await store.browserBack(tabID) } }
                .disabled(tab?.canGoBack != true)
                .accessibilityIdentifier("browser-back")
            Button("Forward", systemImage: "chevron.forward") { perform { [tabID] store in try await store.browserForward(tabID) } }
                .disabled(tab?.canGoForward != true)
                .accessibilityIdentifier("browser-forward")
            Button("Reload", systemImage: "arrow.clockwise") { Self.reload(tabID, host: host, scene: scene) }
                .accessibilityIdentifier("browser-reload")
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
            TextField("Search or enter URL", text: $address)
                .textFieldStyle(.roundedBorder)
                .focused($addressFocused)
                .task {
                    guard needsAddressFocus else { return }
                    needsAddressFocus = false
                    // One turn later (as `BrowserTabView`): set while the field is first attached, the focus is dropped.
                    guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
                    addressFocused = true
                }
                .onSubmit { submitAddress() }
                .accessibilityIdentifier("browser-url-field")
            Button("Open in Default Browser", systemImage: "arrow.up.forward.square") { openExternally() }
                .disabled(externalURL == nil)
                .accessibilityIdentifier("browser-open-external")
            Menu("More", systemImage: "ellipsis") {
                Button("Copy URL") { copyURL() }
                    .disabled(pageURL == nil)
                    .accessibilityIdentifier("browser-menu-copy")
                Button("Open in Default Browser") { openExternally() }
                    .disabled(externalURL == nil)
                    .accessibilityIdentifier("browser-menu-open")
                Divider()
                Button("Reload") { Self.reload(tabID, host: host, scene: scene) }
                    .accessibilityIdentifier("browser-menu-reload")
                Divider()
                Button("Close Tab") {
                    Task { await WorkspaceActions(store: host.store, scene: scene).close(.browser(tabID), in: session) }
                }
                .accessibilityIdentifier("browser-menu-close")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityIdentifier("browser-menu")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.xs)
        .onAppear {
            address = tab?.url ?? ""
            needsAddressFocus = tab?.url.isEmpty ?? true
        }
        .onChange(of: tab?.url) { _, url in
            if !addressFocused { address = url ?? "" }
        }
        .onChange(of: scene.browserAddressFocusRequests[tabID]) { addressFocused = true }
        .onChange(of: addressFocused) { _, focused in
            if focused, let current = host.store.session(session.id) { scene.setFocus(.browser(tabID), in: current) }
        }
    }

    /// A daemon request; its refusal shows in the window's alert.
    private func perform(_ request: @escaping @MainActor (DaemonStore) async throws -> Void) {
        Self.perform(request, host: host, scene: scene)
    }

    private static func perform(_ request: @escaping @MainActor (DaemonStore) async throws -> Void, host: HostScope, scene: SceneModel) {
        let store = host.store
        Task {
            do { try await request(store) } catch { scene.errorMessage = UserMessage.text(for: error) }
        }
    }

    /// Also restarts a remote media tab's ended video (`.ended(.tabGone)` after the host dropped its page, a failure).
    static func reload(_ tabID: BrowserTabID, host: HostScope, scene: SceneModel) {
        scene.requestMediaRestart(tabID)
        perform({ store in try await store.browserReload(tabID) }, host: host, scene: scene)
    }

    private func submitAddress() {
        guard let url = BrowserURL.normalize(address) else {
            NSSound.beep()
            return
        }
        address = url.absoluteString
        perform { [tabID] store in try await store.navigateBrowser(tabID, to: url.absoluteString) }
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
                    Text(UserMessage.text(for: failure))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("browser-host-unavailable")
            case .blank:
                ContentUnavailableView {
                    Label("This Page Isn't Showing", systemImage: "rectangle.dashed")
                } actions: {
                    Button("Reload", action: onReload).accessibilityIdentifier("browser-host-reload")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
