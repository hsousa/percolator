import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// One job's timeline (#708), pushed in the Build Queue sheet: `SlotJobDetailView` over a `SlotJobWindowModel` whose
/// lease on the job's timeline (the `slots.follow`) lives while the screen shows, as the Mac's job window. Its queue row
/// lingers meanwhile (`slotLinger.retain`). While the job is in a live queue the bottom bar offers its actions
/// (`SlotJobActions`): `slot-job-show-session`, `slot-job-run-next`, `slot-job-stop` (asks first) / `slot-job-remove`.
/// A hang/stall report is the host's file: its path is only shown.
struct SlotJobScreen: View {
    let jobID: String
    let scope: HostScope
    /// Nil: read-only.
    let actions: SlotQueueActions?
    let openJob: (String) -> Void
    let showSession: (SessionID) -> Void
    @State private var model: SlotJobWindowModel?

    var body: some View {
        Group {
            if let timeline = model?.timeline {
                SlotJobDetailView(
                    timeline: timeline, children: model?.children ?? [], onOpenJob: openJob, onOpenReport: nil,
                    sessionName: { [store = scope.store] in store.session($0)?.name },
                    waitReason: { [slots = scope.slots, jobID] in SlotWaitReason.of(jobID: jobID, in: slots.shown) })
            } else {
                Color.clear
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
        .navigationTitle(model?.title ?? jobID)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if model == nil {
                model = SlotJobWindowModel(
                    id: SlotJobWindowID(host: scope.ref, jobID: jobID), registry: scope.slotTimelines,
                    source: { [weak store = scope.store] in store?.client })
            }
            // Shown again after a pushed child pops: the same model takes its lease back (`open` is a no-op while held).
            model?.open()
            scope.slotLinger.retain(jobID)
        }
        .onDisappear {
            model?.close()
            scope.slotLinger.release(jobID)
        }
    }

    private var jobActions: (job: SlotJob?, actions: SlotJobActions) {
        let job = scope.slots.shown.jobs.first { $0.id == jobID }
        let known = job.flatMap { SlotQueueActions.shownSession($0, isKnown: isKnown) } != nil
        return (job, SlotJobActions(job: job, isLive: scope.slots.isLive, sessionKnown: known))
    }

    private func isKnown(_ session: SessionID) -> Bool { scope.store.session(session) != nil }

    @ViewBuilder private var actionBar: some View {
        let (job, offered) = jobActions
        if let actions, let job, !offered.isEmpty {
            HStack(spacing: Spacing.m) {
                if let session = offered.showSession {
                    // Re-checked at the tap: the session may have gone since the bar was drawn.
                    Button("Show Session") { if isKnown(session) { showSession(session) } }
                        .accessibilityIdentifier("slot-job-show-session")
                }
                Spacer(minLength: 0)
                if offered.runNext {
                    Button("Run Next", systemImage: "arrow.up.to.line") { Task { await actions.runNext(job) } }
                        .accessibilityIdentifier("slot-job-run-next")
                }
                if let cancel = offered.cancel {
                    Button(cancel.title, role: .destructive) { Task { await actions.requestCancel(job) } }
                        .accessibilityIdentifier(cancel == .stop ? "slot-job-stop" : "slot-job-remove")
                }
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
        }
    }
}
