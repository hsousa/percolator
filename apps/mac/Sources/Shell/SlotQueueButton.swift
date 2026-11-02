import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What the toolbar's queue button shows. Pure.
struct SlotQueueButtonModel: Equatable {
    private let summary: SlotQueueSummary

    init(snapshot: SlotSnapshot) { summary = SlotQueueSummary(snapshot: snapshot) }

    var running: Int { summary.running }
    var waiting: Int { summary.waiting }

    /// Hidden while nothing is queued (also while the queue isn't live: its snapshot is empty then).
    var isVisible: Bool { !summary.isEmpty }

    /// `1 running · 2 waiting` (`SlotQueueSummary.line`, shared with the menu bar helper); empty while hidden.
    var title: String { summary.line ?? "" }

    /// Stopping a running job kills a build or test run: asked first. A waiting one is dropped at once.
    static func asksBeforeCancelling(_ job: SlotJob) -> Bool { job.state == .running }
}

/// The toolbar's queue item: present only while the queue has jobs. Its own `ToolbarContent`, so a queue push re-reads
/// this item, not the whole workspace view. The toolbar animates the item in and out (system insertion animation).
struct SlotQueueToolbarItem: ToolbarContent {
    let slots: SlotQueue
    let scene: SceneModel

    var body: some ToolbarContent {
        if SlotQueueButtonModel(snapshot: slots.snapshot).isVisible {
            ToolbarItem(placement: .primaryAction) {
                SlotQueueButton(slots: slots, scene: scene)
            }
        }
    }
}

/// The toolbar's build/test queue button (`toolbar-slots`): running and waiting counts, opening `slots-popover` with
/// the queue (`SlotQueueList`). Run next prioritizes the job's session; Cancel drops a waiting job at once; on a
/// running one it closes the popover and asks first, in a dialog on the button (never inside the popover). A refusal
/// shows in the window's alert.
struct SlotQueueButton: View {
    let slots: SlotQueue
    let scene: SceneModel
    @State private var showsPopover = false
    /// A running job whose Cancel was clicked: asked about once the popover has closed.
    @State private var pendingStop: SlotJob?
    @State private var stopping: SlotJob?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let model = SlotQueueButtonModel(snapshot: slots.snapshot)
        Button { showsPopover = true } label: {
            Label(model.title, systemImage: "hammer")
                .labelStyle(.titleAndIcon)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(Motion.toggle(reduceMotion: reduceMotion), value: model)
        }
        .help("Build and test queue")
        .accessibilityIdentifier("toolbar-slots")
        .popover(isPresented: $showsPopover, arrowEdge: .bottom) { popover }
        .onChange(of: showsPopover) { _, shown in
            guard !shown, let job = pendingStop else { return }
            pendingStop = nil
            stopping = job
        }
        .confirmationDialog("Stop this running job?", item: $stopping) { job in
            Button("Stop Job", role: .destructive) { cancel(job) }
                .accessibilityIdentifier("slots-stop-confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("slots-stop-cancel")
        } message: { job in
            Text("\(job.displayName) · \(job.shortLabel). Its build or test run is stopped.")
        }
    }

    private var popover: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text("Build & Test Queue").font(.headline)
            ScrollView {
                SlotQueueList(
                    snapshot: slots.snapshot,
                    onRunNext: { job in runNext(job) },
                    onCancel: { job in
                        guard SlotQueueButtonModel.asksBeforeCancelling(job) else { return cancel(job) }
                        pendingStop = job
                        showsPopover = false
                    }
                )
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(Spacing.l)
        .frame(width: 360)
        .frame(maxHeight: 420)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("slots-popover")
    }

    private func runNext(_ job: SlotJob) {
        guard let session = job.sessionID else { return }
        Task {
            do { try await slots.prioritize(session) } catch { scene.errorMessage = UserMessage.text(for: error) }
        }
    }

    private func cancel(_ job: SlotJob) {
        Task {
            do { try await slots.cancel(job) } catch { scene.errorMessage = UserMessage.text(for: error) }
        }
    }
}
