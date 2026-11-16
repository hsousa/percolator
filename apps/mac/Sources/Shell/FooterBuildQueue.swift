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

/// The footer's build queue: `BuildQueueCard` over the host's queue, with the stop confirmation for a running job.
struct FooterBuildQueue: View {
    @State private var model: FooterQueueModel
    /// Space above the card while it shows (0 when it is the first card or hidden).
    private let topSpacing: CGFloat
    /// Opens Settings > Build queue (the card's "Slot settings…" link).
    private let onOpenSettings: (() -> Void)?
    /// Opens a clicked job's window (#707).
    private let onOpen: ((SlotJob) -> Void)?
    /// Names each job's session (the row title).
    private let store: DaemonStore

    init(
        slots: SlotQueue, store: DaemonStore, scene: SceneModel, topSpacing: CGFloat = 0, onOpen: ((SlotJob) -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil
    ) {
        self.topSpacing = topSpacing
        self.onOpen = onOpen
        self.onOpenSettings = onOpenSettings
        self.store = store
        _model = State(initialValue: FooterQueueModel(slots: slots, scene: scene))
    }

    var body: some View {
        // The dialog hangs off this always-present container, never off the card (which hides itself without pools).
        VStack(spacing: 0) {
            BuildQueueCard(
                snapshot: model.slots.snapshot,
                sessionName: { [store] in store.session($0)?.name },
                onRunNext: { job in Task { await model.runNext(job) } },
                onCancel: { job in Task { await model.requestCancel(job) } },
                onOpen: onOpen,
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
}
