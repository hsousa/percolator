import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A browser tab (#444): the host page over the remote video lane (iOS is never This Mac), as the Mac's remote browser
/// tab. Controls = a bottom capsule (#1265) sending the daemon tab's requests (`browser.*`), rules shared in PercolatorUI (`BrowserDaemonTabURL`,
/// `BrowserSiteClear`, `BrowserAppearanceChoice`, `BrowserHistoryStep`); no inspector. Without its record (closed) it
/// says so. Keyed `.id(scope, tab)` by the workspace. Full screen (#1266) is its own cover on the same media session.
/// Notes mode (#1647): its panel takes the capsule's place; full screen has none.
/// The agent's badge (#1681) is at the pane's top, away from the capsule; full screen has its pill there, so at the bottom.
struct BrowserTab: View {
    let tabID: BrowserTabID
    let session: Session
    let scope: HostScope
    /// The window's notes mode of this tab (`SceneViewMemory.notes`), and the agent it last viewed here.
    let notes: TabNotesModel
    let lastViewed: AgentID?
    /// Opens an agent's tab: the one the notes went to, or the one driving the page.
    let showAgent: @MainActor (AgentID) -> Void
    /// The workspace's full screen for this tab (#1266, the title menu's Full Screen).
    @Binding var fullScreen: Bool
    /// Closes this tab through the workspace (its alert shows a refusal).
    let close: @MainActor () async -> Void

    var body: some View {
        if session.browserTabs?.contains(where: { $0.id == tabID }) == true {
            BrowserTabContent(
                tabID: tabID, session: session, scope: scope, notes: notes, lastViewed: lastViewed, showAgent: showAgent,
                fullScreen: $fullScreen, close: close)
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
    let notes: TabNotesModel
    let lastViewed: AgentID?
    let showAgent: @MainActor (AgentID) -> Void
    @Binding var fullScreen: Bool
    let close: @MainActor () async -> Void
    @State private var errorMessage: String?
    @State private var keyboardShown = false
    /// Bumped by Reload / Try Again: the media view restarts an ended stream.
    @State private var restartRequests = 0
    /// The page's video shows here (`BrowserTabAgentGlow`).
    @State private var pageShows = false
    @State private var capsule = BrowserCapsuleState()
    @State private var paneWidth: CGFloat = 0
    @State private var inWindow = false
    @State private var shownNotes = PageNotesShown()
    @State private var notesFocus = PageNotesFocus()
    /// Where the notes panel starts, in the pane.
    @State private var panelTop = CGFloat.infinity
    @Environment(VideoGrace.self) private var grace: VideoGrace?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.issueSessions) private var issues
    /// Clicked in full screen: done once the cover is gone, a sheet presented while it dismisses never shows.
    @State private var clickedInFullScreen: BrowserSectionAction?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private nonisolated static let space = "browser-tab"

    private var key: BrowserTabKey { BrowserTabKey(session: session.id, tab: tabID) }
    private var layout: PageNotesLayout { PageNotesLayout(paneWidth: paneWidth) }
    private var pageLives: Bool { !fullScreen && (grace?.live ?? true) }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Edge to edge (#1284): the page runs under the home indicator, the capsule floats over it within the safe
            // area. Only the symmetric letterbox of the host's viewport is left around it.
            BrowserTabMedia(key: key, session: session, scope: scope, pageShows: $pageShows,
                            keyboardShown: $keyboardShown, restartRequests: restartRequests,
                            report: { errorMessage = $0 },
                            onInput: { [capsule, notes] input in
                                // Out of sight in notes mode: it comes back whole.
                                if !notes.isActive { capsule.update { $0.pageInput(input) } }
                            },
                            notes: BrowserTabNotes(model: notes, layout: layout, panelTop: panelTop, focus: $notesFocus),
                            drawsPage: !fullScreen)
                .ignoresSafeArea(.container, edges: .bottom)
            // Full screen (#1266) has its own pill: the pane keeps its lease, draws neither page nor capsule.
            if !fullScreen {
                BrowserTabAgentBadge(key: key, store: scope.store, pageShows: pageShows, report: { errorMessage = $0 }, showAgent: showAgent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                VStack(spacing: Spacing.s) {
                    NoticeStack(
                        [notes.notice(in: session, providers: scope.store.providers, show: showAgent)].compactMap(\.self),
                        insets: EdgeInsets(top: 0, leading: BrowserCapsule.edgeInset, bottom: 0, trailing: BrowserCapsule.edgeInset),
                        scope: tabID)
                    if notes.isActive {
                        PageNotesPanel(
                            model: notes, session: session, providers: scope.store.providers, lastViewed: lastViewed, layout: layout,
                            focus: $notesFocus)
                            .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named(Self.space)).minY }, action: { panelTop = $0 })
                            .padding([.horizontal, .bottom], BrowserCapsule.edgeInset)
                            .transition(.opacity)
                    } else {
                        BrowserTabCapsule(tabID: tabID, session: session, scope: scope, capsule: capsule, notes: notes, layout: layout,
                                          keyboardShown: $keyboardShown, report: { errorMessage = $0 },
                                          restart: { restartRequests += 1 }, close: close)
                            .transition(.opacity)
                    }
                }
                .animation(Motion.toggle(reduceMotion: reduceMotion), value: notes.isActive)
            }
        }
            .coordinateSpace(.named(Self.space))
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { paneWidth = $0 })
            .whileInWindow { attached in
                inWindow = attached
                tellNotes(shown: attached && pageLives)
            }
            .onChange(of: pageLives) { _, lives in tellNotes(shown: inWindow && lives) }
            .onChange(of: ObjectIdentifier(notes)) { tellNotes(shown: inWindow && pageLives) }
            // Nothing typed is lost when the app is closed from here.
            .onChange(of: scenePhase) { _, phase in if phase != .active { notes.saveEditor() } }
            // The page's own keyboard goes; the address row is what the mode's end brings back.
            .onChange(of: notes.isActive) { _, active in
                guard active else { return }
                keyboardShown = false
                capsule.update { $0.tap() }
            }
            .onChange(of: reduceMotion, initial: true) { _, reduce in capsule.animation = Motion.toggle(reduceMotion: reduce) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("browser-surface")
            .background { IssueSessionPreparation(tabID: tabID, session: session, store: scope.store) }
            // Percolator's section in the page (#1707): as the ⋯ menu's row, out of full screen first.
            .onBrowserSectionAction(for: tabID, in: scope.store) { action in
                guard fullScreen else { return open(action) }
                clickedInFullScreen = action
                fullScreen = false
            }
            // Its own lease on the same key: the ref-counted media session (one stream) outlives the pane's going under it.
            .fullScreenCover(isPresented: $fullScreen, onDismiss: {
                clickedInFullScreen.map(open)
                clickedInFullScreen = nil
            }, content: {
                BrowserFullScreen(tabID: tabID, session: session, scope: scope, errorMessage: $errorMessage, showAgent: { agent in
                    fullScreen = false
                    showAgent(agent)
                }, exit: { fullScreen = false })
            })
            // Under the cover its own alert shows the message.
            .alert("Browser", isPresented: Binding(get: { errorMessage != nil && !fullScreen }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
    }

    private func open(_ action: BrowserSectionAction) {
        guard let offer = WorkItemOffer(action.item, in: session, among: scope.store.sessions) else { return }
        issues?.open(offer, session)
    }

    private func tellNotes(shown: Bool) { shownNotes.tell(notes, shown: shown) }
}

/// Notes mode (#1647) as the page's view needs it.
private struct BrowserTabNotes {
    let model: TabNotesModel
    let layout: PageNotesLayout
    let panelTop: CGFloat
    @Binding var focus: PageNotesFocus

    @MainActor var input: PageNotesTouchInput? {
        guard model.isActive else { return nil }
        return PageNotesTouchInput(model: model, focusRequests: focus.page) { focus.message += 1 }
    }
}

/// The notes over the page, and the page moved up while the note of an element under the panel is written. Its own body: pins
/// and zooming never re-run the tab's.
private struct BrowserTabNotesPlacement: ViewModifier {
    let notes: BrowserTabNotes?
    let viewport: BrowserRemoteViewport
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let geometry = geometry
        let lift = lift(geometry)
        content
            .overlay {
                if let notes, let geometry {
                    PageNotesMarks(model: notes.model, geometry: geometry, layout: notes.layout, panelTop: notes.panelTop)
                }
            }
            .offset(y: -lift)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: lift)
    }

    private var geometry: PageNotesGeometry? {
        guard let notes, notes.model.isActive else { return nil }
        return viewport.pageGeometry
    }

    private func lift(_ geometry: PageNotesGeometry?) -> CGFloat {
        guard let notes, let geometry, notes.layout == .docked, let open = notes.model.editing?.id else { return 0 }
        return geometry.lift(showing: notes.model.pins[open], above: notes.panelTop)
    }
}

/// The capsule's mode for the view (#1265): the pure `BrowserCapsule` kept out of observation, so a page scroll's
/// wheel events redraw nothing until the mode changes. `animation` follows Reduce Motion (the page's input closure
/// lives in UIKit and would keep a stale value).
@MainActor @Observable private final class BrowserCapsuleState {
    private(set) var mode = BrowserCapsule.Mode.expanded
    /// `BrowserCapsule.pageTouches`: the field lets go on each.
    private(set) var pageTouches = 0
    @ObservationIgnored private var capsule = BrowserCapsule()
    @ObservationIgnored var animation: Animation?

    func update(_ change: (inout BrowserCapsule) -> Void) {
        change(&capsule)
        if capsule.pageTouches != pageTouches { pageTouches = capsule.pageTouches }
        guard capsule.mode != mode else { return }
        withAnimation(animation) { mode = capsule.mode }
    }
}

/// The capsule at the pane's bottom (#1265; the pane's nav-bar half keeps only its title menu): always back, forward,
/// the address field (a web address or a host path, #931; one tap edits it), reload and ⋯ (Type on Page, Dev Servers,
/// Copy URL, Open in Safari, Appearance, Clear Site Data, Close Tab); minimized to the host while the page scrolls toward
/// its end.
private struct BrowserTabCapsule: View {
    let tabID: BrowserTabID
    let session: Session
    let scope: HostScope
    let capsule: BrowserCapsuleState
    let notes: TabNotesModel
    let layout: PageNotesLayout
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
    private var mode: BrowserCapsule.Mode { capsule.mode }
    /// Nil: this host's daemon keeps no page notes.
    private var notesOffer: PageNotesOffer? {
        PageNotesOffer(tab: tab, isSupported: store.supportsBrowserNotes, isActive: notes.isActive)
    }

    var body: some View {
        VStack(spacing: Spacing.s) {
            notice
            bar
        }
        .padding(.horizontal, BrowserCapsule.edgeInset)
        .padding(.bottom, BrowserCapsule.edgeInset)
        .popover(isPresented: $showsServers) {
            BrowserServersPopover(ports: ports?.session) { url in
                showsServers = false
                navigate(url.absoluteString)
            }
            .presentationCompactAdaptation(.popover)
        }
        .onAppear {
            address = BrowserAddressField(url: tab?.url)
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
            capsule.update { $0.pageChanged() }
        }
        .onChange(of: addressFocused) { _, focused in
            guard focused else { address.focusLost(); return }
            keyboardShown = false
            capsule.update { $0.tap() }
        }
        // A scroll that minimized the row, a touch on the page or the page's keyboard: the field lets go (`tab.url`
        // then refills it).
        .onChange(of: capsule.mode) { _, mode in if mode != .expanded { addressFocused = false } }
        .onChange(of: capsule.pageTouches) { addressFocused = false }
        .onChange(of: keyboardShown) { _, shown in if shown { addressFocused = false } }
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
        case .minimized:
            minimized
                .transition(.scale(scale: 0.8, anchor: .bottom).combined(with: .opacity))
        }
    }

    private var title: String? { BrowserCapsule.title(url: tab?.url) }

    private func expand() { capsule.update { $0.tap() } }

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
            notesButton
            menu
        }
        .padding(.horizontal, Spacing.xs)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { leaveField() }
    }

    @ViewBuilder private var notesButton: some View {
        let count = tab?.noteCount ?? 0
        if let notesOffer, notesOffer.showsInBar(count: count, layout: layout) {
            PageNotesButton(model: notes, count: count, offer: notesOffer, id: "browser-notes-button")
        }
    }

    private func capsuleButton(_ title: LocalizedStringKey, systemImage: String, id: String,
                               action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) { PaneBarIcon(systemImage: systemImage) }
            .buttonStyle(.plain)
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
            if let notesOffer {
                Button(notesOffer.title, systemImage: "text.bubble") { notes.toggle() }
                    .disabled(!notesOffer.isEnabled)
                    .accessibilityIdentifier("browser-menu-notes")
            }
            Button("Dev Servers…", systemImage: "server.rack") { showsServers = true }
                .accessibilityIdentifier("browser-servers-button")
            Divider()
            Button("Copy URL", systemImage: "doc.on.doc") { copyURL() }
                .disabled(BrowserDaemonTabURL.page(tab) == nil)
                .accessibilityIdentifier("browser-menu-copy")
            Button("Open in Safari", systemImage: "safari") { if let externalURL { openURL(externalURL) } }
                .disabled(externalURL == nil)
                .accessibilityIdentifier("browser-menu-open")
            IssueMenuRows(tab: tab, session: session, store: store)
            Divider()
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
            if store.supportsBrowserSleep {
                Toggle(isOn: Binding(
                    get: { tab?.keepAwake == true },
                    set: { on in perform { [tabID] store in try await store.setBrowserKeepAwake(tab: tabID, keepAwake: on) } }
                )) {
                    Label(BrowserSleepSetting.keepAwakeTitle, systemImage: "cup.and.saucer")
                }
                .accessibilityIdentifier("browser-menu-keep-awake")
            }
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

    /// Done with the address (a submit, VoiceOver's escape): the field lets go of the keyboard.
    private func leaveField() {
        addressFocused = false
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
        if destination != nil { leaveField() }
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
    /// Leaves full screen for the driving agent's tab.
    let showAgent: @MainActor (AgentID) -> Void
    let exit: () -> Void
    @State private var keyboardShown = false
    @State private var restartRequests = 0
    @State private var pageShows = false
    @State private var editing = false

    private var key: BrowserTabKey { BrowserTabKey(session: session.id, tab: tabID) }

    var body: some View {
        FullScreenCover(holdsControls: editing, exit: exit) {
            BrowserTabMedia(key: key, session: session, scope: scope, pageShows: $pageShows,
                            keyboardShown: $keyboardShown, restartRequests: restartRequests,
                            report: { errorMessage = $0 }, onInput: { _ in }, background: .black)
        } controls: {
            BrowserFullScreenControls(tabID: tabID, session: session, scope: scope, editing: $editing,
                                      report: { errorMessage = $0 },
                                      reload: { restartRequests += 1 })
        }
        .overlay(alignment: .bottom) {
            // Not while an address is typed: over the keyboard it would reach the pill on a phone on its side.
            BrowserTabAgentBadge(
                key: key, store: scope.store, pageShows: pageShows && !editing, report: { errorMessage = $0 }, showAgent: showAgent)
                .accessibilityAction(.escape) { exit() }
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
            .buttonStyle(.plain)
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
            .buttonStyle(.plain)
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
    @Binding var pageShows: Bool
    @Binding var keyboardShown: Bool
    let restartRequests: Int
    let report: @MainActor (String) -> Void
    /// Every input the page was sent (the capsule follows touches and scrolls).
    let onInput: @MainActor (BrowserRemoteInput) -> Void
    /// Nil: no notes here (full screen).
    var notes: BrowserTabNotes?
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
                                  notes: notes?.input, onInput: onInput)
                    .overlay { BrowserTabAgentCursor(media: media, key: key, store: scope.store, viewport: viewport) }
                    .modifier(BrowserTabNotesPlacement(notes: notes, viewport: viewport))
                BrowserTabSleepPicture(media: media, key: key, store: scope.store)
                BrowserTabAgentGlow(media: media, key: key, store: scope.store, pageShows: $pageShows)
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

/// The woken tab's last view until its video shows the loaded page (#1666). A leaf view, like the overlay.
private struct BrowserTabSleepPicture: View {
    let media: BrowserMediaSession
    let key: BrowserTabKey
    let store: DaemonStore

    var body: some View {
        BrowserSleepPicture(
            tabID: key.tab, tab: store.session(key.session)?.browserTabs?.first { $0.id == key.tab }, store: store,
            pageShows: media.hasPicture,
            failed: BrowserRemoteOverlayContent.of(phase: media.phase, hasVideo: media.hasPicture).isFailure, fits: true)
    }
}

/// The cursor of an agent acting on the page (#1682), while its video shows. A leaf view, like the overlay.
private struct BrowserTabAgentCursor: View {
    let media: BrowserMediaSession
    let key: BrowserTabKey
    let store: DaemonStore
    let viewport: BrowserRemoteViewport

    var body: some View {
        if BrowserRemoteOverlayContent.of(phase: media.phase, hasVideo: media.hasPicture) == .none {
            BrowserAgentCursorLayer(key: key, store: store, geometry: viewport.pageGeometry)
        }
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
        .contentMargins(.bottom, PaneBarMetrics.control + BrowserCapsule.edgeInset + Spacing.s, for: .scrollContent)
        .background(Color(uiColor: .systemBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-empty-state")
        .onAppear { BrowserPortsFollow.update(&ports, follows: true) { SessionLease.acquire(session, from: scope.portsSessions) } }
        .onDisappear { BrowserPortsFollow.release(&ports) }
    }
}
