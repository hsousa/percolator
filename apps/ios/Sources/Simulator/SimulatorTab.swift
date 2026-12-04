import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A simulator tab (#294): the shared `SimulatorSurface` over the host's lane (iOS is never This Mac). Its record in
/// `session.simulatorTabs` names the device; without one (closed) it says so. Keyed `.id(tabID)` by the workspace.
struct SimulatorTab: View {
    let tabID: SimulatorTabID
    let session: Session
    let scope: HostScope
    let drafts: ComposerDrafts
    @Binding var scene: ClientSceneState
    /// Shows the agent's tab once a screenshot landed in its draft.
    let revealAgent: @MainActor (AgentID) async -> Void

    var body: some View {
        if let record = session.simulatorTabs?.first(where: { $0.id == tabID }) {
            SimulatorTabContent(tabID: tabID, udid: record.udid, sessionID: session.id, scope: scope, drafts: drafts,
                                scene: $scene, revealAgent: revealAgent)
        } else {
            ContentUnavailableView("Simulator tab closed", systemImage: "iphone.slash")
                .emptyStateFill()
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("simulator-tab-closed")
        }
    }
}

/// The live tab: a `SimulatorTabController` made on appear, holding the device while the view is on screen.
private struct SimulatorTabContent: View {
    let tabID: SimulatorTabID
    let udid: String?
    let sessionID: SessionID
    let scope: HostScope
    let drafts: ComposerDrafts
    @Binding var scene: ClientSceneState
    let revealAgent: @MainActor (AgentID) async -> Void
    @State private var controller: SimulatorTabController?
    @State private var flashOpacity = 0.0
    @State private var errorMessage: String?
    /// The window Save…'s share sheet goes over (an iPad may show several).
    @State private var window = WindowBox()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Video stops once the app stayed in the background past its grace (#1196), and comes back with it.
    @Environment(VideoGrace.self) private var grace: VideoGrace?

    var body: some View {
        // A stable container: the lifecycle modifiers must sit on a view that exists before the controller does.
        ZStack {
            Color.clear
            WindowReader(box: window).frame(width: 0, height: 0).accessibilityHidden(true)
            if let controller, let lease = controller.lease, let stream = controller.stream {
                SimulatorSurface(session: lease.session, stream: stream, decoder: controller.decoder, toast: controller.toast,
                                 isLocalHost: false, showsFrame: scene.simulatorShowsFrame,
                                 frameImage: { [controller] frame in await controller.frameImage(for: frame) },
                                 // Its controls in the nav bar, the device frameless (#1264).
                                 actions: controller.actions, chrome: .navigationBar)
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
            if grace?.live ?? true { made.show(udid: udid) }
        }
        .onChange(of: udid) { _, new in if grace?.live ?? true { controller?.show(udid: new) } }
        .onChange(of: grace?.live ?? true) { _, live in
            if live { controller?.show(udid: udid) } else { controller?.hide() }
        }
        .onDisappear { controller?.hide() }
        .onChange(of: controller?.flashes) { _, _ in
            guard !reduceMotion else { return }
            flashOpacity = 1
            withAnimation(.easeOut(duration: 0.25)) { flashOpacity = 0 }
        }
        .alert("Simulator", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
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
            coreAgent: { store.session(sessionID)?.coreAgentID },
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
