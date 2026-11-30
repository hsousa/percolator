import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The footer's build queue: `BuildQueueCard` over the host's queue (rows from `HostScope.slotLinger`), each row's
/// popover a `SlotJobPopover` on the host's timelines, with the stop confirmation for a running job.
struct FooterBuildQueue: View {
    @State private var model: SlotQueueActions
    private let scene: SceneModel
    /// Space above the card while it shows (0 when it is the first card or hidden).
    private let topSpacing: CGFloat
    private let host: HostScope
    @Environment(AppModel.self) private var app

    init(host: HostScope, scene: SceneModel, topSpacing: CGFloat = 0) {
        self.topSpacing = topSpacing
        self.host = host
        self.scene = scene
        _model = State(initialValue: SlotQueueActions(slots: host.slots, onError: { [weak scene] in scene?.errorMessage = $0 }))
    }

    var body: some View {
        let store = host.store
        // The dialog hangs off this always-present container, never off the card (which hides itself without pools).
        VStack(spacing: 0) {
            BuildQueueCard(
                snapshot: model.slots.snapshot,
                entries: host.slotLinger.entries,
                sessionName: { [store] in store.session($0)?.name },
                projectTile: { [store, icons = host.projectIcons] job in
                    SlotProjectTile.resolve(
                        job: job, sessionProject: job.sessionID.flatMap { store.session($0)?.projectID }, projects: store.projects,
                        imageData: { icons.image(for: $0, token: $1) })
                },
                onRunNext: { job in Task { await model.runNext(job) } },
                onCancel: { job in Task { await model.requestCancel(job) } },
                detail: { job in AnyView(popover(job)) },
                onDetailShown: { [linger = host.slotLinger] in linger.retain($0) },
                onDetailHidden: { [linger = host.slotLinger] in linger.release($0) }
            )
            .padding(.top, SidebarFooterModel.showsQueue(model.slots.snapshot) ? topSpacing : 0)
        }
        .confirmationDialog("Stop this running job?", item: $model.stopping) { job in
            Button("Stop Job", role: .destructive) { Task { await model.confirmStop(job) } }
                .accessibilityIdentifier("slots-stop-confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("slots-stop-cancel")
        } message: { job in
            // Named as its row is (#596).
            let name = SlotJobPresentation.title(job, sessionName: job.sessionID.flatMap { store.session($0)?.name })
            Text("\(name) · \(job.shortLabel). Its build or test run is stopped.")
        }
        .onChange(of: model.slots.snapshot.revision) { reconcile() }
        .onChange(of: model.slots.isLive) { reconcile() }
    }

    private func reconcile() { model.reconcile(snapshot: model.slots.snapshot, isLive: model.slots.isLive) }

    private func popover(_ job: SlotJob) -> some View {
        let ref = host.ref, store = host.store
        return SlotJobPopover(
            id: SlotJobWindowID(host: ref, jobID: job.id), registry: host.slotTimelines, source: { [weak store] in store?.client },
            onOpenWindow: { [app] in app.openSlotJob(SlotJobWindowID(host: ref, jobID: job.id)) },
            // Shown only for a session this client knows (#746), re-checked at the tap.
            onShowSession: SlotQueueActions.shownSession(job) { store.session($0) != nil }.map { _ in
                { [scene, weak store] in
                    guard let store, let id = SlotQueueActions.shownSession(job, isKnown: { store.session($0) != nil }) else { return }
                    scene.selectedSessionID = id
                }
            },
            onOpenJob: { [app] id in app.openSlotJob(SlotJobWindowID(host: ref, jobID: id)) },
            onOpenReport: ref == .local && !app.options.isUITesting ? { SlotJobWindow.reveal($0) } : nil,
            waitReason: { [slots = model.slots] in SlotWaitReason.of(jobID: job.id, in: slots.snapshot) })
    }
}
