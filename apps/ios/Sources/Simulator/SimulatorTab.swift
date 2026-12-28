import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A simulator tab (#294): the shared `SimulatorSurface` over the host's lane (iOS is never This Mac). Its record in
/// `session.simulatorTabs` names the device; without one (closed) it says so. Keyed `.id(tabID)` by the workspace.
/// Full screen (#1266) is its own cover over the same controller (stream, decoder, hold).
struct SimulatorTab: View {
    let tabID: SimulatorTabID
    let session: Session
    let scope: HostScope
    let drafts: ComposerDrafts
    @Binding var scene: ClientSceneState
    /// The workspace's full screen for this tab (the title menu's Full Screen).
    @Binding var fullScreen: Bool
    /// The window's notes mode of this tab (`SceneViewMemory.notes`), and the agent it last viewed here.
    let notes: TabNotesModel
    let lastViewed: AgentID?
    /// Opens an agent's tab: the one the notes went to.
    let showAgent: @MainActor (AgentID) -> Void
    /// Shows the agent's tab once a screenshot landed in its draft.
    let revealAgent: @MainActor (AgentID) async -> Void

    var body: some View {
        if let record = session.simulatorTabs?.first(where: { $0.id == tabID }) {
            SimulatorTabContent(tabID: tabID, udid: record.udid, sessionID: session.id, scope: scope, drafts: drafts,
                                notes: notes, lastViewed: lastViewed, showAgent: showAgent,
                                scene: $scene, fullScreen: $fullScreen, revealAgent: revealAgent)
        } else {
            ContentUnavailableView("Simulator tab closed", systemImage: "iphone.slash")
                .emptyStateFill()
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("simulator-tab-closed")
        }
    }
}

/// The live tab: a `SimulatorTabController` made on appear, holding the device while the pane or its full-screen cover
/// shows it (`SimulatorTabController.Place`: the pane disappears under the cover, one stream all along).
private struct SimulatorTabContent: View {
    let tabID: SimulatorTabID
    let udid: String?
    let sessionID: SessionID
    let scope: HostScope
    let drafts: ComposerDrafts
    let notes: TabNotesModel
    let lastViewed: AgentID?
    let showAgent: @MainActor (AgentID) -> Void
    @Binding var scene: ClientSceneState
    @Binding var fullScreen: Bool
    let revealAgent: @MainActor (AgentID) async -> Void
    @State private var controller: SimulatorTabController?
    @State private var flashOpacity = 0.0
    @State private var errorMessage: String?
    /// The window Save…'s share sheet goes over (an iPad may show several).
    @State private var window = WindowBox()
    @State private var paneWidth: CGFloat = 0
    @State private var inWindow = false
    @State private var notesShown = PageNotesShown()
    @State private var notesFocus = PageNotesFocus()
    /// Where the notes panel starts, in the pane, and what the device leaves free for it.
    @State private var panelTop = CGFloat.infinity
    @State private var panelHeight = PageNotesLayout.reservedHeight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Video stops once the app stayed in the background past its grace (#1196), and comes back with it.
    @Environment(VideoGrace.self) private var grace: VideoGrace?
    @Environment(\.scenePhase) private var scenePhase

    private var layout: PageNotesLayout { PageNotesLayout(paneWidth: paneWidth) }
    private var deviceLives: Bool { !fullScreen && (grace?.live ?? true) }

    private var surfaceNotes: SimulatorSurfaceNotes {
        SimulatorSurfaceNotes(
            model: notes, tab: tabID, store: scope.store, lastViewed: { [lastViewed] _ in lastViewed }, showAgent: showAgent,
            focus: $notesFocus, layout: layout, panelTop: panelTop, panelHeight: panelHeight)
    }

    var body: some View {
        // A stable container: the lifecycle modifiers must sit on a view that exists before the controller does.
        ZStack {
            Color.clear
            WindowReader(box: window).frame(width: 0, height: 0).accessibilityHidden(true)
            // Full screen draws it in the cover (#1266): the pane stays (and holds) without a second picture; back from
            // it, a new picture takes the decoder's layer.
            if !fullScreen, let controller, let lease = controller.lease, let stream = controller.stream {
                SimulatorSurface(session: lease.session, stream: stream, decoder: controller.decoder, toast: controller.toast,
                                 isLocalHost: false, showsFrame: scene.simulatorShowsFrame,
                                 frameImage: { [controller] frame in await controller.frameImage(for: frame) },
                                 // Its controls in the nav bar, the device frameless (#1264).
                                 actions: controller.actions, chrome: .navigationBar, notes: surfaceNotes)
                    .id(lease.session.key)
                    // The note's editor comes over the device, which moves up itself: never a smaller one.
                    .ignoresSafeArea(.keyboard)
                Color.white
                    .opacity(flashOpacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                notesPanel
            }
        }
        .coordinateSpace(.named(SimulatorSurfaceNotes.space))
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { paneWidth = $0 })
        // In a window, never `onAppear`/`onDisappear` (#1280: the stray disappear left the tab blank on screen). Under
        // the full-screen cover the pane may leave its window: the cover's place holds the device meanwhile.
        .whileInWindow { attached in
            inWindow = attached
            notesShown.tell(notes, shown: attached && deviceLives)
            if attached {
                let made = controller ?? makeController()
                controller = made
                made.appear(.pane, udid: udid, live: grace?.live ?? true)
            } else {
                controller?.disappear(.pane)
            }
        }
        .onChange(of: deviceLives) { _, lives in notesShown.tell(notes, shown: inWindow && lives) }
        .onChange(of: ObjectIdentifier(notes)) { notesShown.tell(notes, shown: inWindow && deviceLives) }
        // Nothing typed is lost when the app is closed from here.
        .onChange(of: scenePhase) { _, phase in if phase != .active { notes.saveEditor() } }
        .onChange(of: udid) { _, new in controller?.update(udid: new, live: grace?.live ?? true) }
        .onChange(of: grace?.live ?? true) { _, live in controller?.update(udid: udid, live: live) }
        .fullScreenCover(isPresented: $fullScreen) {
            // Always the cover's chrome (its Exit): never an empty screen while the controller is still to come.
            SimulatorFullScreen(controller: controller, udid: udid, errorMessage: $errorMessage) { fullScreen = false }
        }
        .onChange(of: controller?.flashes) { _, _ in
            guard !reduceMotion else { return }
            flashOpacity = 1
            withAnimation(.easeOut(duration: 0.25)) { flashOpacity = 0 }
        }
        // Under the cover its own alert shows the message.
        .alert("Simulator", isPresented: Binding(get: { errorMessage != nil && !fullScreen }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    /// The notes' composer, pick or open note under the device, and what became of them.
    private var notesPanel: some View {
        VStack(spacing: Spacing.s) {
            if let session = scope.store.session(sessionID) {
                NoticeStack(
                    [notes.notice(in: session, providers: scope.store.providers, show: showAgent)].compactMap(\.self),
                    insets: EdgeInsets(top: 0, leading: BrowserCapsule.edgeInset, bottom: 0, trailing: BrowserCapsule.edgeInset),
                    scope: tabID)
                if notes.isActive {
                    PageNotesPanel(
                        model: notes, session: session, providers: scope.store.providers, lastViewed: lastViewed, layout: layout,
                        focus: $notesFocus)
                        .padding([.horizontal, .bottom], BrowserCapsule.edgeInset)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { height in
                            if notes.editing == nil { panelHeight = max(panelHeight, height) }
                        })
                        .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named(SimulatorSurfaceNotes.space)).minY }, action: { panelTop = $0 })
                        .transition(.opacity)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: notes.isActive)
    }

    private func makeController() -> SimulatorTabController {
        let store = scope.store
        let tabID = tabID
        let sessionID = sessionID
        let drafts = drafts
        let scope = scope
        let scene = $scene
        let report: @MainActor (String) -> Void = { errorMessage = $0 }
        let hooks = SimulatorTabController.Hooks(
            setDevice: { udid in
                do {
                    try await store.setSimulatorTabDevice(tabID, udid: udid, session: sessionID)
                } catch {
                    report(ErrorMessage.text(for: error))
                }
            },
            coreAgent: { store.session(sessionID)?.defaultAgent?.id },
            attach: { stored, agent in drafts.draft(for: agent, scope: scope, scene: scene).attachStored(stored) },
            // iOS has no image size setting of its own: the project's, else the standard one (as its composer).
            imageSize: { agent in ImageSizePolicy.effective(client: .standard, agent: agent, store: store) },
            report: report,
            setShowsFrame: { scene.wrappedValue.simulatorShowsFrame = $0 },
            reveal: revealAgent
        )
        return SimulatorTabController(
            sessionID: sessionID, isLocal: false, registry: scope.simulatorSessions,
            source: { store.client }, hooks: hooks, screenshots: IOSSimulatorScreenshots(window: window))
    }
}

/// The tab full screen (#1266): the same controller's device, frameless and edge to edge, its controls (Home, Rotate,
/// Screenshot, ⋯; no picker) in the cover's pill.
private struct SimulatorFullScreen: View {
    let controller: SimulatorTabController?
    let udid: String?
    @Binding var errorMessage: String?
    let exit: () -> Void
    @State private var bar: PaneBarContent?
    @Environment(VideoGrace.self) private var grace: VideoGrace?

    var body: some View {
        FullScreenCover(exit: exit) {
            ZStack {
                if let controller, let lease = controller.lease, let stream = controller.stream {
                    SimulatorSurface(session: lease.session, stream: stream, decoder: controller.decoder, toast: controller.toast,
                                     isLocalHost: false, showsFrame: false,
                                     frameImage: { [controller] frame in await controller.frameImage(for: frame) },
                                     actions: controller.actions, chrome: .fullScreen)
                        .id(lease.session.key)
                }
            }
            .onPreferenceChange(PaneBarKey.self) { published in
                MainActor.assumeIsolated { bar = published }
            }
        } controls: {
            bar?.view
        }
        .onAppear { controller?.appear(.fullScreen, udid: udid, live: grace?.live ?? true) }
        .onDisappear { controller?.disappear(.fullScreen) }
        // As the pane's (which may be out of the window under the cover): the grace stops and resumes the video.
        .onChange(of: grace?.live ?? true) { _, live in controller?.update(udid: udid, live: live) }
        .alert("Simulator", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }
}
