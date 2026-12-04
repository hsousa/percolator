import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A browser tab (#444): the host page over the remote video lane (iOS is never This Mac), as the Mac's remote browser
/// tab. Controls = a bottom capsule (#1265) sending the daemon tab's requests (`browser.*`), rules shared in PercolatorUI (`BrowserDaemonTabURL`,
/// `BrowserSiteClear`, `BrowserAppearanceChoice`, `BrowserHistoryStep`); no inspector. Without its record (closed) it
/// says so. Keyed `.id(scope, tab)` by the workspace. Full screen (#1266) is its own cover on the same media session.
struct BrowserTab: View {
    let tabID: BrowserTabID
    let session: Session
    let scope: HostScope
    /// The workspace's full screen for this tab (#1266, the title menu's Full Screen).
    @Binding var fullScreen: Bool
    /// Closes this tab through the workspace (its alert shows a refusal).
    let close: @MainActor () async -> Void

    var body: some View {
        if session.browserTabs?.contains(where: { $0.id == tabID }) == true {
            BrowserTabContent(tabID: tabID, session: session, scope: scope, fullScreen: $fullScreen, close: close)
        } else {
            ContentUnavailableView("Browser tab closed", systemImage: "globe")
                .emptyStateFill()
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("browser-tab-closed")
        }
    }
}

private struct BrowserTabContent: View {
    let tabID: BrowserTabID
    let session: Session
    let scope: HostScope
    @Binding var fullScreen: Bool
    let close: @MainActor () async -> Void
    @State private var errorMessage: String?
    @State private var keyboardShown = false
    /// Bumped by Reload / Try Again: the media view restarts an ended stream.
    @State private var restartRequests = 0
    @State private var capsule = BrowserCapsuleState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        BrowserTabMedia(key: BrowserTabKey(session: session.id, tab: tabID), session: session, scope: scope,
                        keyboardShown: $keyboardShown, restartRequests: restartRequests,
                        report: { errorMessage = $0 },
                        onInput: { [capsule] input in capsule.update { $0.pageInput(input) } },
                        drawsPage: !fullScreen)
            .overlay(alignment: .bottom) {
                // Full screen (#1266) has its own pill: the pane keeps its lease, draws neither page nor capsule.
                if !fullScreen {
                    BrowserTabCapsule(tabID: tabID, session: session, scope: scope, capsule: capsule,
                                      keyboardShown: $keyboardShown, report: { errorMessage = $0 },
                                      restart: { restartRequests += 1 }, close: close)
                }
            }
            .onChange(of: reduceMotion, initial: true) { _, reduce in capsule.animation = Motion.toggle(reduceMotion: reduce) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("browser-surface")
            // Its own lease on the same key: the ref-counted media session (one stream) outlives the pane's going under it.
            .fullScreenCover(isPresented: $fullScreen) {
                BrowserFullScreen(tabID: tabID, session: session, scope: scope, errorMessage: $errorMessage) { fullScreen = false }
            }
            // Under the cover its own alert shows the message.
            .alert("Browser", isPresented: Binding(get: { errorMessage != nil && !fullScreen }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
    }
}

/// The capsule's mode for the view (#1265): the pure `BrowserCapsule` kept out of observation, so a page scroll's
/// wheel events redraw nothing until the mode changes. `animation` follows Reduce Motion (the page's input closure
/// lives in UIKit and would keep a stale value).
@MainActor @Observable private final class BrowserCapsuleState {
    private(set) var mode: BrowserCapsule.Mode?
    @ObservationIgnored private var capsule = BrowserCapsule()
    @ObservationIgnored var animation: Animation?

    /// Once per shown tab: a new tab opens expanded.
    func start(_ initial: BrowserCapsule) {
        guard mode == nil else { return }
        capsule = initial
        mode = initial.mode
    }

    func update(_ change: (inout BrowserCapsule) -> Void) {
        change(&capsule)
        guard capsule.mode != mode else { return }
        withAnimation(animation) { mode = capsule.mode }
    }
}

/// The Safari-style capsule at the pane's bottom (#1265; the pane's nav-bar half keeps only its title menu). Collapsed:
/// the host chip and the page's host; minimized while the page scrolls toward its end; tapped: back, forward, the
/// address field (a web address or a host path, #931), reload and ⋯ (Type on Page, Dev Servers, Copy URL, Open in
/// Safari, Appearance, Clear Site Data, Close Tab).
private struct BrowserTabCapsule: View {
    let tabID: BrowserTabID
    let session: Session
    let scope: HostScope
    let capsule: BrowserCapsuleState
    @Binding var keyboardShown: Bool
    let report: @MainActor (String) -> Void
    let restart: @MainActor () -> Void
    let close: @MainActor () async -> Void
    @Environment(\.openURL) private var openURL
    /// Follows the tab's URL unless the person edits it (#1230; #931 local paths).
    @State private var address = BrowserAddressField()
    @State private var showsServers = false
    @State private var ports: SessionLease<PortsSession>?
    @State private var confirmingClear = false
    @State private var clearModel = BrowserSiteClearModel()
    @FocusState private var addressFocused: Bool

    private var store: DaemonStore { scope.store }
    private var tab: PercolatorProtocol.BrowserTab? { session.browserTabs?.first { $0.id == tabID } }
    private var site: String? { BrowserSiteClear.site(of: tab) }
    private var projectPath: String? { store.projects.first { $0.id == session.projectID }?.path }
    private var hostReadOnly: Bool { BrowserSiteClear.isHostReadOnly(store.connection) }
    /// iOS is always another device than the host: a host's localhost page never opens here.
    private var externalURL: URL? { BrowserDaemonTabURL.external(tab, isRemote: true) }
    private var mode: BrowserCapsule.Mode { capsule.mode ?? BrowserCapsule.initial(for: tab).mode }

    var body: some View {
        VStack(spacing: Spacing.s) {
            notice
            bar
        }
        .padding(.horizontal, Spacing.m)
        .padding(.bottom, Spacing.s)
        .popover(isPresented: $showsServers) {
            BrowserServersPopover(ports: ports?.session) { url in
                showsServers = false
                navigate(url.absoluteString)
            }
            .presentationCompactAdaptation(.popover)
        }
        .onAppear {
            address = BrowserAddressField(url: tab?.url)
            capsule.start(BrowserCapsule.initial(for: tab))
            followPorts(showsServers)
        }
        .task {
            // A new tab: type the address straight away (one turn later: set while the field attaches, it is dropped).
            guard BrowserDaemonTabURL.shouldFocusAddress(tab), (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
            addressFocused = true
        }
        .onDisappear { BrowserPortsFollow.release(&ports) }
        .onChange(of: showsServers) { _, shown in followPorts(shown) }
        .onChange(of: tab?.url) { _, url in
            address.follow(url, focused: addressFocused)
            // Focus alone isn't typing (#1230): only an edit keeps the address row.
            let editing = addressFocused && address.isEdited
            capsule.update { $0.pageChanged(editing: editing) }
        }
        .onChange(of: addressFocused) { _, focused in
            guard focused else { address.focusLost(); return }
            keyboardShown = false
            capsule.update { $0.tap() }
        }
        .onChange(of: capsule.mode) { _, mode in
            // However the row went (a page touch, a scroll), its field lets go: `tab.url` then refills it.
            if mode != .expanded { addressFocused = false }
        }
        .onChange(of: keyboardShown) { _, shown in
            if shown { capsule.update { $0.collapse() } }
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

    @ViewBuilder
    private var bar: some View {
        switch mode {
        case .expanded:
            addressRow
                .transition(.scale(scale: 0.95, anchor: .bottom).combined(with: .opacity))
        case .collapsed:
            collapsed
                .transition(.scale(scale: 0.95, anchor: .bottom).combined(with: .opacity))
        case .minimized:
            minimized
                .transition(.scale(scale: 0.8, anchor: .bottom).combined(with: .opacity))
        }
    }

    private var title: String? { BrowserCapsule.title(url: tab?.url) }

    private func expand() { capsule.update { $0.tap() } }

    /// The host chip and the page's host; a tap anywhere expands.
    private var collapsed: some View {
        HStack(spacing: Spacing.s) {
            if let label = BrowserHostChip.label(ref: scope.ref, name: scope.connection.name) {
                Text(label)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .padding(.horizontal, Spacing.s)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .onTapGesture { expand() }
                    .accessibilityLabel(label)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { expand() }
                    .accessibilityIdentifier("browser-host-chip")
            }
            Button(action: expand) {
                Text(verbatim: title ?? String(localized: "Search or enter URL"))
                    .foregroundStyle(title == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, minHeight: PaneBarMetrics.control)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Address"))
            .accessibilityValue(Text(verbatim: title ?? ""))
            .accessibilityHint(Text("Shows the address field and page controls"))
            .accessibilityIdentifier("browser-capsule")
        }
        .padding(.horizontal, Spacing.m)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    /// While the page scrolls toward its end: the host, small; still a 44 pt target.
    private var minimized: some View {
        Button(action: expand) {
            Text(verbatim: title ?? "")
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, Spacing.xs)
                .glassEffect(in: .capsule)
                .frame(minWidth: PaneBarMetrics.control * 2, minHeight: PaneBarMetrics.control)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // Only the pill takes touches: the page's bottom stays reachable on either side.
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(Text("Address"))
        .accessibilityValue(Text(verbatim: title ?? ""))
        .accessibilityIdentifier("browser-capsule")
    }

    private var addressRow: some View {
        HStack(spacing: 0) {
            capsuleButton("Back", systemImage: "chevron.backward", id: "browser-back") { step(.back) }
                .disabled(!BrowserHistoryStep.back.isPossible(in: tab))
            capsuleButton("Forward", systemImage: "chevron.forward", id: "browser-forward") { step(.forward) }
                .disabled(!BrowserHistoryStep.forward.isPossible(in: tab))
            TextField("Search or enter URL", text: $address.text, selection: $address.selection)
                .textFieldStyle(.plain)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($addressFocused)
                .onSubmit { submitAddress() }
                .padding(.horizontal, Spacing.s)
                .frame(maxWidth: .infinity, minHeight: PaneBarMetrics.control)
                .background(.quaternary.opacity(0.5), in: Capsule())
                .accessibilityIdentifier("browser-url-field")
            capsuleButton("Reload", systemImage: "arrow.clockwise", id: "browser-reload") { reload() }
            menu
        }
        .padding(.horizontal, Spacing.xs)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { collapseRow() }
    }

    private func capsuleButton(_ title: LocalizedStringKey, systemImage: String, id: String,
                               action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) { PaneBarIcon(systemImage: systemImage) }
            .buttonStyle(.borderless)
            .help(Text(title))
            .accessibilityLabel(Text(title))
            .accessibilityIdentifier(id)
    }

    private var menu: some View {
        PaneBarMenu {
            Button(keyboardShown ? "Hide Keyboard" : "Type on Page", systemImage: keyboardShown ? "keyboard.chevron.compact.down" : "keyboard") {
                addressFocused = false
                keyboardShown.toggle()
            }
            .accessibilityIdentifier("browser-keyboard")
            Button("Dev Servers…", systemImage: "server.rack") { showsServers = true }
                .accessibilityIdentifier("browser-servers-button")
            Divider()
            Button("Copy URL", systemImage: "doc.on.doc") { copyURL() }
                .disabled(BrowserDaemonTabURL.page(tab) == nil)
                .accessibilityIdentifier("browser-menu-copy")
            Button("Open in Safari", systemImage: "safari") { if let externalURL { openURL(externalURL) } }
                .disabled(externalURL == nil)
                .accessibilityIdentifier("browser-menu-open")
            Picker(selection: Binding(
                get: { BrowserAppearanceChoice(tab?.appearance) },
                set: { choice in perform { [tabID] store in try await store.setBrowserAppearance(tab: tabID, appearance: choice.stored) } }
            )) {
                ForEach(BrowserAppearanceChoice.allCases) { choice in
                    Text(choice.label).tag(choice).accessibilityIdentifier(choice.accessibilityIdentifier)
                }
            } label: {
                Label("Appearance", systemImage: "circle.lefthalf.filled")
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("browser-menu-appearance")
            Divider()
            Button(BrowserSiteClear.menuTitle(site: site), systemImage: "trash") { confirmingClear = true }
                .disabled(!BrowserSiteClear.isEnabled(
                    site: site, hostReadOnly: hostReadOnly, isClearing: clearModel.isClearing, hasProject: projectPath != nil))
                .accessibilityIdentifier("browser-menu-clear")
            Divider()
            Button("Close Tab", systemImage: "xmark", role: .destructive) { Task { await close() } }
                .accessibilityIdentifier("browser-menu-close")
        }
        .help(Text("More"))
        .accessibilityLabel(Text("More"))
        .accessibilityIdentifier("browser-menu")
    }

    @ViewBuilder
    private var notice: some View {
        switch clearModel.notice {
        case .cleared(let site)?:
            noticeRow(BrowserSiteClear.clearedNotice(site: site), id: "browser-clear-cleared")
        case .failed(let message)?:
            noticeRow(message, id: "browser-clear-error")
        case nil:
            EmptyView()
        }
    }

    private func noticeRow(_ text: String, id: String) -> some View {
        HStack {
            Text(verbatim: text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .accessibilityIdentifier(id)
            Spacer()
            Button("Dismiss", systemImage: "xmark") { clearModel.dismissNotice() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .frame(width: PaneBarMetrics.control, height: PaneBarMetrics.control)
                .accessibilityIdentifier("browser-clear-dismiss")
        }
        .padding(.leading, Spacing.m)
        .glassEffect(in: .rect(cornerRadius: 16))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// Leaves the address row (a submit, VoiceOver's escape): the field lets go of the keyboard.
    private func collapseRow() {
        addressFocused = false
        capsule.update { $0.collapse() }
    }

    private func followPorts(_ follows: Bool) {
        BrowserPortsFollow.update(&ports, follows: follows) { SessionLease.acquire(session.id, from: scope.portsSessions) }
    }

    /// A daemon request; its refusal shows in the tab's alert.
    private func perform(_ request: @escaping @MainActor (DaemonStore) async throws -> Void) {
        let store = store
        let report = report
        Task {
            do { try await request(store) } catch { report(ErrorMessage.text(for: error)) }
        }
    }

    /// The person's own step: their edit in the address field goes (#1230).
    private func step(_ step: BrowserHistoryStep) {
        address.discardEdit(url: tab?.url)
        perform { [tabID] store in
            switch step {
            case .back: try await store.browserBack(tabID)
            case .forward: try await store.browserForward(tabID)
            }
        }
    }

    /// Also restarts an ended video (the host dropped its page, a failure).
    private func reload() {
        restart()
        address.discardEdit(url: tab?.url)
        perform { [tabID] store in try await store.browserReload(tabID) }
    }

    private func navigate(_ url: String) {
        perform { [tabID] store in try await store.navigateBrowser(tabID, to: url) }
    }

    /// A web address navigates to its normalized URL; a path is the host's to resolve, kept as typed until the tab
    /// reports its `file://` URL. Neither: the field keeps the text.
    private func submitAddress() {
        let destination = BrowserURL.address(address.text)
        if destination != nil { collapseRow() }
        switch destination {
        case .web(let url):
            address.submitted(url.absoluteString, isPath: false)
            navigate(url.absoluteString)
        case .file(let path):
            address.submitted(path, isPath: true)
            perform { [tabID] store in try await store.navigateBrowser(tabID, toPath: path) }
        case nil:
            break
        }
    }

    private func copyURL() {
        guard let url = BrowserDaemonTabURL.page(tab) else { return }
        UIPasteboard.general.string = url.absoluteString
    }

    private func clearSiteData() {
        guard let site, let path = projectPath else { return }
        let store = store
        Task { await clearModel.clear(site: site) { try await store.clearBrowserSiteData(project: path, site: site) } }
    }
}

/// The tab full screen (#1266): the host's page scaled from its viewport onto this screen (aspect-fit on black, two
/// fingers zoom and pan as inline; never `browser.geometry`), its own media lease on the tab's key (the same stream); the
/// pill holds Back, Reload and the address.
private struct BrowserFullScreen: View {
    let tabID: BrowserTabID
    let session: Session
    let scope: HostScope
    @Binding var errorMessage: String?
    let exit: () -> Void
    @State private var keyboardShown = false
    @State private var restartRequests = 0
    @State private var editing = false

    var body: some View {
        FullScreenCover(holdsControls: editing, exit: exit) {
            BrowserTabMedia(key: BrowserTabKey(session: session.id, tab: tabID), session: session, scope: scope,
                            keyboardShown: $keyboardShown, restartRequests: restartRequests,
                            report: { errorMessage = $0 }, onInput: { _ in }, background: .black)
        } controls: {
            BrowserFullScreenControls(tabID: tabID, session: session, scope: scope, editing: $editing,
                                      report: { errorMessage = $0 },
                                      reload: { restartRequests += 1 })
        }
        .alert("Browser", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }
}

/// The full-screen pill's browser controls (#1266): Back, Reload and the address field (a web address or a host path,
/// as the capsule's), in one glass capsule.
private struct BrowserFullScreenControls: View {
    let tabID: BrowserTabID
    let session: Session
    let scope: HostScope
    @Binding var editing: Bool
    let report: @MainActor (String) -> Void
    let reload: @MainActor () -> Void
    @State private var address = ""
    @FocusState private var focused: Bool

    private var tab: PercolatorProtocol.BrowserTab? { session.browserTabs?.first { $0.id == tabID } }

    var body: some View {
        HStack(spacing: 0) {
            Button { perform { [tabID] store in try await store.browserBack(tabID) } } label: {
                PaneBarIcon(systemImage: "chevron.backward")
            }
            .buttonStyle(.borderless)
            .disabled(!BrowserHistoryStep.back.isPossible(in: tab))
            .help(Text("Back"))
            .accessibilityLabel(Text("Back"))
            .accessibilityIdentifier("browser-fullscreen-back")
            Button {
                reload()
                perform { [tabID] store in try await store.browserReload(tabID) }
            } label: {
                PaneBarIcon(systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help(Text("Reload"))
            .accessibilityLabel(Text("Reload"))
            .accessibilityIdentifier("browser-fullscreen-reload")
            TextField("Search or enter URL", text: $address)
                .textFieldStyle(.plain)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($focused)
                .onSubmit { submit() }
                .padding(.horizontal, Spacing.s)
                .frame(maxWidth: .infinity, minHeight: PaneBarMetrics.control)
                .background(.quaternary.opacity(0.5), in: Capsule())
                .accessibilityIdentifier("browser-fullscreen-url-field")
        }
        .padding(.horizontal, Spacing.xs)
        .glassEffect(.regular.interactive(), in: .capsule)
        .onAppear { address = tab?.url ?? "" }
        .onChange(of: tab?.url) { _, url in if !focused { address = url ?? "" } }
        .onChange(of: focused) { _, now in editing = now }
    }

    private func perform(_ request: @escaping @MainActor (DaemonStore) async throws -> Void) {
        let store = scope.store
        let report = report
        Task {
            do { try await request(store) } catch { report(ErrorMessage.text(for: error)) }
        }
    }

    /// As the capsule's: a web address navigates, a path is the host's to resolve; neither keeps the text.
    private func submit() {
        switch BrowserURL.address(address) {
        case .web(let url):
            focused = false
            address = url.absoluteString
            perform { [tabID] store in try await store.navigateBrowser(tabID, to: url.absoluteString) }
        case .file(let path):
            focused = false
            perform { [tabID] store in try await store.navigateBrowser(tabID, toPath: path) }
        case nil:
            break
        }
    }
}

/// The page as video (#317 on the Mac): holds a `HostScope.browserMedia` lease for `key` while shown, taken once the
/// view has a size (the budget is its backing pixels), from the first non-zero geometry and again on every appear.
/// Never sends `browser.geometry`: a remote viewer doesn't resize the page. A blank tab shows the dev servers. The lease
/// goes once `VideoGrace` ends (the app stayed in the background, #1196) and comes back with it.
private struct BrowserTabMedia: View {
    let key: BrowserTabKey
    let session: Session
    let scope: HostScope
    @Binding var keyboardShown: Bool
    let restartRequests: Int
    let report: @MainActor (String) -> Void
    /// Every input the page was sent (the capsule follows touches and scrolls).
    let onInput: @MainActor (BrowserRemoteInput) -> Void
    /// False while the tab is full screen (#1266): the lease stays, the cover draws the page.
    var drawsPage = true
    /// Around the letterboxed page: the system background inline, black full screen (#1266).
    var background = Color(uiColor: .systemBackground)
    @Environment(\.displayScale) private var displayScale
    @Environment(VideoGrace.self) private var grace: VideoGrace?
    @State private var lease: SessionLease<BrowserMediaSession>?
    @State private var size: CGSize = .zero
    @State private var viewport = BrowserRemoteViewport()
    @State private var restarts = BrowserRemoteRestarts()

    private var tab: PercolatorProtocol.BrowserTab? { session.browserTabs?.first { $0.id == key.tab } }

    var body: some View {
        ZStack {
            if drawsPage, let media = lease?.session, let decoder = scope.browserMediaDecoders.decoder(for: key) {
                BrowserRemotePage(media: media, decoder: decoder, viewport: viewport, keyboardShown: $keyboardShown,
                                  onInput: onInput)
                BrowserTabOverlay(media: media, restarts: restarts, tabExists: tab != nil)
                if BrowserDaemonTabURL.showsEmptyState(
                    tab, overlayShowsFailure: BrowserRemoteOverlayContent.of(phase: media.phase, hasVideo: media.hasPicture).isFailure) {
                    BrowserTabEmptyState(session: session.id, scope: scope, tabID: key.tab, report: report)
                }
            } else {
                Color.clear
            }
        }
        .background(background)
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { newSize in
            size = newSize
            attachIfNeeded()
        })
        .onAppear { attachIfNeeded() }
        .onChange(of: restartRequests) { lease?.session.start() }  // no-op while running
        .onChange(of: grace?.live ?? true) { _, live in
            if live { attachIfNeeded() } else { detach() }
        }
        .onDisappear {
            restarts.cancel()
            keyboardShown = false
            detach()
        }
    }

    /// Released a turn later: entering or leaving full screen (#1266), the other view's lease on the key comes in that
    /// turn whichever order SwiftUI runs their appear and disappear, so the media session (one stream) never stops.
    private func detach() {
        guard let lease else { return }
        self.lease = nil
        let scope = scope
        let key = key
        Task { @MainActor in
            lease.release()
            if scope.browserMedia.existing(key) == nil { scope.browserMediaDecoders.forget(key) }
        }
    }

    private func attachIfNeeded() {
        guard lease == nil, grace?.live ?? true, size.width > 0, size.height > 0 else { return }
        scope.browserMediaDecoders.setBudget(BrowserMediaDecoders.maxPixels(size: size, scale: displayScale), for: key)
        lease = SessionLease.acquire(key, from: scope.browserMedia)
    }
}

private struct BrowserTabOverlay: View {
    let media: BrowserMediaSession
    let restarts: BrowserRemoteRestarts
    let tabExists: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let content = BrowserRemoteOverlayContent.of(phase: media.phase, hasVideo: media.hasPicture)
        Group {
            switch content {
            case .none:
                EmptyView()
            case .connecting:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("browser-remote-connecting")
            case .reconnecting:
                Label(content.title ?? "", systemImage: "wifi.exclamationmark")
                    .font(.callout)
                    .padding(.horizontal, Spacing.m)
                    .padding(.vertical, Spacing.xs)
                    .background(.regularMaterial, in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(Spacing.s)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("browser-remote-reconnecting")
            case .tabGone, .ended, .failed:
                ContentUnavailableView {
                    Label(content.title ?? "", systemImage: "rectangle.dashed")
                } actions: {
                    if content.offersRetry {
                        Button("Try Again") { media.start() }.accessibilityIdentifier("browser-remote-retry")
                    }
                }
                .emptyStateFill()
                .background(Color(uiColor: .systemBackground))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("browser-remote-ended")
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: content)
        .onChange(of: media.phase, initial: true) { _, phase in
            weak let session = media
            restarts.phaseChanged(phase, tabExists: tabExists) { session?.start() }
        }
    }
}

/// A blank tab: the session's dev servers to open (the ports followed while it shows).
private struct BrowserTabEmptyState: View {
    let session: SessionID
    let scope: HostScope
    let tabID: BrowserTabID
    let report: @MainActor (String) -> Void
    @State private var ports: SessionLease<PortsSession>?

    var body: some View {
        let servers = ports?.session.servers ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text("Dev Servers").font(.headline)
                switch BrowserServersContent.of(phase: ports?.session.phase, hasServers: !servers.isEmpty) {
                case .loading:
                    BrowserServersLoading()
                case .empty:
                    Text("No servers running. Enter an address below.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("browser-servers-empty")
                case .list:
                    BrowserServersList(servers: servers) { url in
                        let store = scope.store
                        let report = report
                        Task {
                            do { try await store.navigateBrowser(tabID, to: url.absoluteString) } catch { report(ErrorMessage.text(for: error)) }
                        }
                    }
                }
            }
            .padding(Spacing.l)
            .contentColumn(ContentWidth.statePanel)
        }
        // The capsule floats over the bottom (#1265): the last server stays reachable above it.
        .contentMargins(.bottom, PaneBarMetrics.control + Spacing.l, for: .scrollContent)
        .background(Color(uiColor: .systemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-empty-state")
        .onAppear { BrowserPortsFollow.update(&ports, follows: true) { SessionLease.acquire(session, from: scope.portsSessions) } }
        .onDisappear { BrowserPortsFollow.release(&ports) }
    }
}
