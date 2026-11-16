import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The footer queue's actions. Run next prioritizes the job's session; Cancel drops a waiting job at once and, on a
/// running one, sets `stopping` so the view asks first. A refusal shows in the window's alert.
@MainActor @Observable
final class FooterQueueModel {
    let slots: SlotQueue
    let scene: SceneModel
    /// A running job whose Cancel was clicked, awaiting the confirmation.
    var stopping: SlotJob?

    init(slots: SlotQueue, scene: SceneModel) {
        self.slots = slots
        self.scene = scene
    }

    /// Show Session from a job's popover: selects its session when this client knows it (`isKnown`).
    func showSession(of job: SlotJob, isKnown: (SessionID) -> Bool) {
        guard let id = job.sessionID, isKnown(id) else { return }
        scene.selectedSessionID = id
    }

    /// Stopping a running job kills a build or test run: asked first. A waiting one is dropped at once.
    nonisolated static func asksBeforeCancelling(_ job: SlotJob) -> Bool { job.state == .running }

    func runNext(_ job: SlotJob) async {
        guard let session = job.sessionID else { return }
        do { try await slots.prioritize(session) } catch { scene.errorMessage = ErrorMessage.text(for: error) }
    }

    func requestCancel(_ job: SlotJob) async {
        guard Self.asksBeforeCancelling(job) else { return await cancel(job) }
        stopping = job
    }

    /// Drops a stale prompt: the job left the queue (finished or cancelled elsewhere), or the queue isn't live.
    func reconcile(snapshot: SlotSnapshot, isLive: Bool) {
        guard let job = stopping else { return }
        if !isLive || !snapshot.jobs.contains(where: { $0.id == job.id }) { stopping = nil }
    }

    /// Stops `job`, the one the dialog was shown for: SwiftUI clears `stopping` when the dialog dismisses, before the
    /// button's task runs, so the job comes from the dialog, never from `stopping`.
    func confirmStop(_ job: SlotJob) async {
        stopping = nil
        await cancel(job)
    }

    private func cancel(_ job: SlotJob) async {
        do { try await slots.cancel(job) } catch { scene.errorMessage = ErrorMessage.text(for: error) }
    }
}

/// The footer's build queue: `BuildQueueCard` over the host's queue (rows from `HostScope.slotLinger`), each row's
/// popover a `SlotJobPopover` on the host's timelines, with the stop confirmation for a running job.
struct FooterBuildQueue: View {
    @State private var model: FooterQueueModel
    /// Space above the card while it shows (0 when it is the first card or hidden).
    private let topSpacing: CGFloat
    /// Opens Settings > Build queue (the card's "Slot settings…" link).
    private let onOpenSettings: (() -> Void)?
    private let host: HostScope
    @Environment(AppModel.self) private var app

    init(host: HostScope, scene: SceneModel, topSpacing: CGFloat = 0, onOpenSettings: (() -> Void)? = nil) {
        self.topSpacing = topSpacing
        self.onOpenSettings = onOpenSettings
        self.host = host
        _model = State(initialValue: FooterQueueModel(slots: host.slots, scene: scene))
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
                onDetailHidden: { [linger = host.slotLinger] in linger.release($0) },
                onOpenSettings: onOpenSettings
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
            onShowSession: job.sessionID.flatMap { store.session($0) } == nil ? nil : { model.showSession(of: job) { store.session($0) != nil } },
            onOpenJob: { [app] id in app.openSlotJob(SlotJobWindowID(host: ref, jobID: id)) },
            onOpenReport: ref == .local && !app.options.isUITesting ? { SlotJobWindow.reveal($0) } : nil,
            memoryWait: { [slots = model.slots] in slots.snapshot.jobs.first { $0.id == job.id }?.memoryWait })
    }
}
