import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The footer's build queue: the compact `BuildQueueCard` over the host's queue, and its popover (#1378): the whole queue
/// (rows from `HostScope.slotLinger`) with the selected row's detail beside it, a `SlotJobPopover` on the host's timelines
/// or a `SlotSimulatorPopover` (ADR 0044). The stop and shut down questions show over the popover, so declining returns to
/// the list. Reads `slots.shown`, never `snapshot` (the simulator detail does).
struct FooterBuildQueue: View {
    @State private var model: SlotQueueActions
    @State private var presentation = BuildQueuePresentation()
    /// The card's trailing edge in the window, and the screen beside it when a detail opens.
    @State private var cardTrailing: CGFloat = 0
    @State private var room: CGFloat = .infinity
    private let scene: SceneModel
    private let host: HostScope
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(host: HostScope, scene: SceneModel) {
        self.host = host
        self.scene = scene
        _model = State(initialValue: SlotQueueActions(slots: host.slots, onError: { [weak scene] in scene?.errorMessage = $0 }))
    }

    var body: some View {
        // The observers hang off this always-present container, never off the card (which hides itself without pools).
        VStack(spacing: 0) {
            BuildQueueCard(
                snapshot: model.slots.shown, entries: host.slotLinger.entries, sessionName: sessionName, projectTile: projectTile,
                presentation: $presentation
            ) {
                questions(BuildQueuePopover(selection: presentation.selection) { list } detail: { detail($0) })
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxX } action: { cardTrailing = $0 }
        .onChange(of: model.slots.shown) { reconcile() }
        .onChange(of: model.slots.isLive) { reconcile() }
        .onChange(of: scene.queueRequest, initial: true) { showAskedSimulator() }
        .onChange(of: host.slotLinger.entries.map(\.id)) { reconcile() }
        // An open job's row outlives its exit (`SlotQueueLinger.retain`).
        .onChange(of: shownJob) { old, new in
            if let old { host.slotLinger.release(old) }
            if let new { host.slotLinger.retain(new) }
        }
        .onDisappear { if let shownJob { host.slotLinger.release(shownJob) } }
        // A question left open goes with the popover, never back with the next one.
        .onChange(of: presentation.isOpen) { _, isOpen in
            guard !isOpen else { return }
            model.stopping = nil
            model.shuttingDown = nil
        }
    }

    private var shownJob: String? {
        if case .job(let id) = presentation.selection { id } else { nil }
    }

    private var sessionName: (SessionID) -> String? {
        { [store = host.store] in store.session($0)?.name }
    }

    private var projectTile: (SlotJob) -> SlotProjectTile {
        { [store = host.store, icons = host.projectIcons] job in
            SlotProjectTile.resolve(
                job: job, sessionProject: job.sessionID.flatMap { store.session($0)?.projectID }, projects: store.projects,
                imageData: { icons.image(for: $0, token: $1) })
        }
    }

    private var list: some View {
        var simulators = simulators
        simulators?.onOpen = { select(.simulator($0.udid)) }
        return SlotQueueList(
            pools: model.slots.shown.pools, entries: host.slotLinger.entries, sessionName: sessionName, projectTile: projectTile,
            onRunNext: { job in Task { await model.runNext(job) } },
            onCancel: { job in Task { await model.requestCancel(job) } },
            onOpen: { select(.job($0.id)) },
            maxListHeight: BuildQueueSummary.listMaxHeight
        )
        .simulators(simulators)
        .selection(presentation.selection)
    }

    private func select(_ row: BuildQueuePresentation.Selection) {
        // The popover never becomes the main window: that is the card's.
        if let window = NSApp.mainWindow, let screen = window.screen {
            room = screen.visibleFrame.maxX - window.frame.minX - cardTrailing
        }
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { presentation.select(row) }
    }

    @ViewBuilder private func detail(_ selection: BuildQueuePresentation.Selection) -> some View {
        switch selection {
        case .job(let id):
            if let job = host.slotLinger.entries.first(where: { $0.id == id })?.job { jobDetail(job) }
        case .simulator(let udid):
            if let simulators {
                SlotSimulatorPopover(
                    udid: udid, slots: model.slots, section: simulators, sessionName: sessionName,
                    source: { [weak store = host.store] in store?.client }, dismiss: { presentation.close() })
            }
        }
    }

    private func questions(_ content: some View) -> some View {
        content
            .confirmationDialog("Stop this running job?", item: $model.stopping) { job in
                Button("Stop Job", role: .destructive) { Task { await model.confirmStop(job) } }
                    .accessibilityIdentifier("slots-stop-confirm")
                Button("Cancel", role: .cancel) {}
                    .accessibilityIdentifier("slots-stop-cancel")
            } message: { job in
                // Named as its row is (#596).
                let name = SlotJobPresentation.title(job, sessionName: job.namingSessionID.flatMap(sessionName))
                Text("\(name) · \(job.shortLabel). Its build or test run is stopped.")
            }
            .alert(
                Text(verbatim: model.shuttingDown?.prompt.title ?? ""), isPresented: shutDownShown, presenting: model.shuttingDown
            ) { request in
                Button("Cancel", role: .cancel) {}
                    .accessibilityIdentifier("sim-shutdown-cancel")
                Button("Shut Down", role: .destructive) { Task { await model.confirmShutDown(request) } }
                    .accessibilityIdentifier("sim-shutdown-confirm")
            } message: { request in
                if let message = request.prompt.message { Text(verbatim: message) }
            }
    }

    private var shutDownShown: Binding<Bool> {
        Binding(get: { model.shuttingDown != nil }, set: { if !$0 { model.shuttingDown = nil } })
    }

    private func reconcile() {
        let shown = model.slots.shown
        model.reconcile(snapshot: shown, isLive: model.slots.isLive)
        presentation.reconcile(
            isVisible: SidebarFooterModel.showsQueue(shown), jobs: host.slotLinger.entries.map(\.id),
            simulators: shown.simulators?.map(\.udid) ?? [])
        showAskedSimulator()
    }

    /// A clicked high-CPU notification (#1573): its simulator's detail (`BuildQueueRequest`).
    private func showAskedSimulator() {
        guard host.ref == .local, let request = scene.queueRequest else { return }
        let answer = request.answer(isLive: model.slots.isLive, snapshot: model.slots.shown, now: .now)
        guard answer != .wait else { return }
        scene.queueRequest = nil
        switch answer {
        case .wait, .drop: break
        case .list: presentation.open()
        case .simulator(let udid): presentation.show(.simulator(udid))
        }
    }

    private var simulators: SlotSimulatorSection? {
        let store = host.store, icons = host.projectIcons
        let owner: @MainActor (BootedSimulator) -> SlotSimulatorOwner? = {
            SlotSimulatorOwner.resolve($0, store: store, imageData: { icons.image(for: $0, token: $1) })
        }
        var section = SlotSimulatorSection(
            snapshot: model.slots.shown, total: model.slots.simulatorFootprint, owner: owner,
            support: SlotSimulatorSupport(peerVersion: store.link?.welcome.protocolVersion),
            onShowSession: { [scene] device in
                guard let session = device.sessionID.flatMap({ store.session($0) }) else { return }
                presentation.close()
                scene.selectedSessionID = session.id
                Task { await WorkspaceActions(store: store, scene: scene).openSimulator(udid: device.udid, in: session) }
            },
            onShutDown: { [model] device in
                let user = owner(device)?.session
                Task { await model.requestShutDown(device, usedBy: user) }
            },
            onKeep: { [model] device in Task { await model.keep(device) } })
        section?.isShuttingDown = { [model] in model.shutdownsInFlight.contains($0.udid) }
        return section
    }

    private func jobDetail(_ job: SlotJob) -> some View {
        let ref = host.ref, store = host.store
        return SlotJobPopover(
            id: SlotJobWindowID(host: ref, jobID: job.id), registry: host.slotTimelines, source: { [weak store] in store?.client },
            onOpenWindow: { [app] in app.openSlotJob(SlotJobWindowID(host: ref, jobID: job.id)) },
            // Shown only for a session this client knows (#746), re-checked at the tap.
            onShowSession: SlotQueueActions.shownSession(job) { store.session($0) != nil }.map { _ in
                { [scene, weak store] in
                    guard let store, let id = SlotQueueActions.shownSession(job, isKnown: { store.session($0) != nil }) else { return }
                    presentation.close()
                    scene.selectedSessionID = id
                }
            },
            onOpenJob: { [app] id in app.openSlotJob(SlotJobWindowID(host: ref, jobID: id)) },
            onOpenReport: ref == .local && !app.options.isUITesting ? { SlotJobWindow.reveal($0) } : nil,
            sessionName: sessionName,
            waitReason: { [slots = model.slots] in SlotWaitReason.of(jobID: job.id, in: slots.shown) },
            width: BuildQueuePopoverMetrics.jobDetailWidth(room: room))
    }
}
