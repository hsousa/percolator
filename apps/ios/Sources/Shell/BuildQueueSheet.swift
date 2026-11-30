import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The shown host's build queue (#708, `build-queue-sheet`): the summary (`build-queue-summary`), pool meters and queue
/// rows (`SlotQueueList` over `HostScope.slotLinger`), then Recent runs (`slots.timelines`; `build-queue-run-<job>`,
/// `build-queue-recent-empty|failure|refresh`). A row or run pushes its `SlotJobScreen`; parent/child links push theirs.
/// Cancel on a running job asks first (`slots-stop-confirm`); a refusal shows in the sheet's alert.
struct BuildQueueSheet: View {
    let scope: HostScope
    /// Closes the sheet on the job's session (the shell selects it).
    let showSession: (SessionID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var path: [String] = []
    @State private var alert: QueueAlert
    @State private var actions: SlotQueueActions
    /// Loaded on appear, again when the queue goes live, whenever its jobs change and on Refresh (as the Mac's pane).
    @State private var recent: SlotRecentRuns

    @Observable @MainActor final class QueueAlert {
        var message: String?
    }

    init(scope: HostScope, showSession: @escaping (SessionID) -> Void) {
        self.scope = scope
        self.showSession = showSession
        let alert = QueueAlert()
        _alert = State(initialValue: alert)
        _actions = State(initialValue: SlotQueueActions(slots: scope.slots, onError: { alert.message = $0 }))
        _recent = State(initialValue: SlotRecentRuns(store: scope.store))
    }

    var body: some View {
        NavigationStack(path: $path) {
            list
                .navigationTitle("Build Queue")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { dismiss() }
                            .accessibilityIdentifier("build-queue-close")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Refresh", systemImage: "arrow.clockwise") { Task { await recent.load() } }
                            .disabled(recent.isLoading)
                            .accessibilityIdentifier("build-queue-recent-refresh")
                    }
                }
                .navigationDestination(for: String.self) { jobID in
                    SlotJobScreen(
                        jobID: jobID, scope: scope, actions: actions, openJob: { path.append($0) },
                        showSession: showSession)
                }
        }
        .confirmationDialog("Stop this running job?", isPresented: stoppingShown, presenting: actions.stopping) { job in
            Button("Stop Job", role: .destructive) { Task { await actions.confirmStop(job) } }
                .accessibilityIdentifier("slots-stop-confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("slots-stop-cancel")
        } message: { job in
            let name = SlotJobPresentation.title(job, sessionName: job.sessionID.flatMap { scope.store.session($0)?.name })
            Text("\(name) · \(job.shortLabel). Its build or test run is stopped.")
        }
        .alert("Couldn’t do that", isPresented: Binding(get: { alert.message != nil }, set: { if !$0 { alert.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alert.message ?? "")
        }
        .task(id: scope.slots.isLive) { await recent.load() }
        .onChange(of: scope.slots.snapshot.jobs.map(\.id)) {
            reconcile()
            Task { await recent.load() }
        }
        .onChange(of: scope.slots.isLive) { reconcile() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("build-queue-sheet")
    }

    private var stoppingShown: Binding<Bool> {
        Binding(get: { actions.stopping != nil }, set: { if !$0 { actions.stopping = nil } })
    }

    private func reconcile() { actions.reconcile(snapshot: scope.slots.snapshot, isLive: scope.slots.isLive) }

    private var list: some View {
        let snapshot = scope.slots.snapshot
        let store = scope.store
        return List {
            Section {
                SlotQueueList(
                    pools: snapshot.pools, entries: scope.slotLinger.entries, sessionName: { [store] in store.session($0)?.name },
                    projectTile: { [store, icons = scope.projectIcons] job in
                        SlotProjectTile.resolve(
                            job: job, sessionProject: job.sessionID.flatMap { store.session($0)?.projectID }, projects: store.projects,
                            imageData: { icons.image(for: $0, token: $1) })
                    },
                    onRunNext: { job in Task { await actions.runNext(job) } },
                    onCancel: { job in Task { await actions.requestCancel(job) } },
                    onOpen: { path.append($0.id) })
            } header: {
                Text(verbatim: BuildQueueCard.summaryText(for: snapshot, entries: scope.slotLinger.entries))
                    .monospacedDigit()
                    .accessibilityIdentifier("build-queue-summary")
            }
            recentRuns
        }
        .listStyle(.insetGrouped)
    }

    private var recentRuns: some View {
        Section {
            if let failure = recent.failure {
                Text(verbatim: failure).foregroundStyle(.secondary)
                    .accessibilityIdentifier("build-queue-recent-failure")
            }
            if recent.runs.isEmpty, recent.failure == nil {
                Text(recent.isLoading ? "Loading…" : "No runs yet").foregroundStyle(.secondary)
                    .accessibilityIdentifier("build-queue-recent-empty")
            }
            // The clock inside each row: a TimelineView around the ForEach would be ONE List cell holding every run.
            ForEach(recent.runs) { run in
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    SlotRecentRunRow(SlotRecentRunPresentation(run: run, now: context.date)) { path.append(run.jobID) }
                }
            }
        } header: {
            Text("Recent runs")
        } footer: {
            Text("Tap a run for its output and progress.")
        }
    }
}
