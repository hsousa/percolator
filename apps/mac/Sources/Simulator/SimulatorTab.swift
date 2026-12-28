import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A simulator tab (#290), keyed `.id(tabID)` by `SurfaceBody`. Its record in `session.simulatorTabs` names the device;
/// a surface without one (tab closed, an older layout) shows `simulator-tab-closed`.
struct SimulatorTab: View {
    let tabID: SimulatorTabID
    let session: Session
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        if let record = Self.record(tabID, in: session) {
            SimulatorTabContent(tabID: tabID, udid: record.udid, sessionID: session.id, scene: scene, host: host)
        } else {
            ContentUnavailableView("Simulator tab closed", systemImage: "iphone.slash")
                .emptyStateFill()
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("simulator-tab-closed")
        }
    }

    /// The tab's record; nil = closed (or a surface an older layout kept without one).
    static func record(_ tabID: SimulatorTabID, in session: Session) -> PercolatorProtocol.SimulatorTab? {
        session.simulatorTabs?.first { $0.id == tabID }
    }
}

/// The live tab: a `SimulatorTabController` made on appear, holding the device while the view is on screen.
private struct SimulatorTabContent: View {
    let tabID: SimulatorTabID
    let udid: String?
    let sessionID: SessionID
    let scene: SceneModel
    let host: HostScope
    @State private var controller: SimulatorTabController?
    @State private var flashOpacity = 0.0
    @State private var notesFocus = PageNotesFocus()
    @State private var notesShown = PageNotesShown()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var notes: TabNotesModel { scene.notesModel(for: SimulatorTabKey(session: sessionID, tab: tabID), store: host.store) }

    private var surfaceNotes: SimulatorSurfaceNotes {
        SimulatorSurfaceNotes(
            model: notes, tab: tabID, store: host.store, lastViewed: { [scene] in scene.lastViewedAgent(in: $0) },
            showAgent: { [host, scene, sessionID] agent in
                guard let session = host.store.session(sessionID) else { return }
                Task { await WorkspaceActions(store: host.store, scene: scene).openAgentTab(agent, in: session) }
            }, focus: $notesFocus)
    }

    var body: some View {
        // A stable container: the lifecycle modifiers must sit on a view that exists before the controller does.
        ZStack {
            Color.clear
            if let controller, let lease = controller.lease, let stream = controller.stream {
                SimulatorSurface(session: lease.session, stream: stream, decoder: controller.decoder, toast: controller.toast,
                                 isLocalHost: controller.isLocal, showsFrame: scene.simulatorShowsFrame,
                                 frameImage: { [controller] frame in await controller.frameImage(for: frame) },
                                 actions: controller.actions, notes: surfaceNotes)
                    .id(lease.session.key)
                Color.white
                    .opacity(flashOpacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onAppear {
            let made = controller ?? makeController()
            controller = made
            made.show(udid: udid)
            notesShown.tell(notes, shown: true)
        }
        .onChange(of: udid) { _, new in controller?.show(udid: new) }
        .onChange(of: ObjectIdentifier(notes)) { notesShown.tell(notes, shown: true) }
        .onDisappear {
            controller?.hide()
            notesShown.tell(notes, shown: false)
        }
        .onChange(of: controller?.flashes) { _, _ in
            guard !reduceMotion else { return }
            flashOpacity = 1
            withAnimation(.easeOut(duration: 0.25)) { flashOpacity = 0 }
        }
    }

    private func makeController() -> SimulatorTabController {
        let store = host.store
        let tabID = tabID
        let sessionID = sessionID
        let scene = scene
        let hooks = SimulatorTabController.Hooks(
            setDevice: { udid in
                // The session as it is when picked, not as it was when this view was made.
                guard let current = store.session(sessionID) else { return }
                await WorkspaceActions(store: store, scene: scene).setSimulatorDevice(tabID, udid: udid, in: current)
            },
            coreAgent: { store.session(sessionID)?.defaultAgent?.id },
            attach: { stored, agent in scene.attachToComposer(stored, agent: agent) },
            imageSize: { agent in ImageSizePolicy.effective(client: ImageSizeSetting.current(), agent: agent, store: store) },
            report: { scene.errorMessage = $0 },
            setShowsFrame: { scene.setSimulatorShowsFrame($0) },
            reveal: { agent in await WorkspaceActions(store: store, scene: scene).revealAgent(agent, in: sessionID) }
        )
        return SimulatorTabController(
            sessionID: sessionID, isLocal: host.ref == .local, registry: host.simulatorSessions,
            source: { store.client }, hooks: hooks, screenshots: SimulatorScreenshotActions(host: host),
            readFile: { try await LocalFullScreenshotReader.read($0, expectedSize: $1) })
    }
}
