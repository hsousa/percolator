import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The shown host's build queue (#708, `build-queue-sheet`): the summary (`build-queue-summary`), pool meters and queue
/// rows (`SlotQueueList` over `HostScope.slotLinger`), then Recent runs (`slots.timelines`; `build-queue-run-<job>`,
/// `build-queue-recent-empty|failure|refresh`). A row or run pushes its `SlotJobScreen`; parent/child links push theirs.
/// Cancel on a running job asks first (`slots-stop-confirm`); a refusal shows in the sheet's alert.
/// Booted simulators (ADR 0044): the meter with the pool meters, then their own section (`SlotSimulatorRow`, swipe Keep
/// and Shut Down); an in-use or outside one asks first (`sim-shutdown-confirm`). Tapping one pushes its
/// `SlotSimulatorScreen` (#1308), popped once the device leaves the inventory.
struct BuildQueueSheet: View {
    let scope: HostScope
    /// Closes the sheet on the job's session (the shell selects it).
    let showSession: (SessionID) -> Void
    /// Closes the sheet on the session's simulator tab for the device.
    let showSimulator: (SessionID, String) -> Void

    @Environment(\.dismiss) private var dismiss
    /// A pushed page: a job's, or a booted simulator's.
    enum Route: Hashable {
        case job(String)
        case simulator(udid: String)
    }

    @State private var path: [Route] = []
    @State private var alert: QueueAlert
    @State private var actions: SlotQueueActions
    /// Loaded on appear, again when the queue goes live, whenever its jobs change and on Refresh (as the Mac's pane).
    @State private var recent: SlotRecentRuns

    @Observable @MainActor final class QueueAlert {
        var message: String?
    }

    init(
        scope: HostScope, showSession: @escaping (SessionID) -> Void, showSimulator: @escaping (SessionID, String) -> Void
    ) {
        self.scope = scope
        self.showSession = showSession
        self.showSimulator = showSimulator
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
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .job(let jobID):
                        SlotJobScreen(
                            jobID: jobID, scope: scope, actions: actions, openJob: { path.append(.job($0)) },
                            showSession: showSession)
                    case .simulator(let udid):
                        if let section = simulators {
                            SlotSimulatorScreen(udid: udid, scope: scope, section: section, done: { dismiss() })
                                .modifier(shutDownQuestion(isShown: shutDownShown))
                        }
                    }
                }
        }
        .confirmationDialog("Stop this running job?", isPresented: stoppingShown, presenting: actions.stopping) { job in
            Button("Stop Job", role: .destructive) { Task { await actions.confirmStop(job) } }
                .accessibilityIdentifier("slots-stop-confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("slots-stop-cancel")
        } message: { job in
            let name = SlotJobPresentation.title(job, sessionName: job.namingSessionID.flatMap { scope.store.session($0)?.name })
            Text("\(name) · \(job.shortLabel). Its build or test run is stopped.")
        }
        .alert("Couldn’t do that", isPresented: Binding(get: { alert.message != nil }, set: { if !$0 { alert.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alert.message ?? "")
        }
        .task(id: scope.slots.isLive) { await recent.load() }
        .task(id: scope.slots.shown.jobs.map(\.id)) { await recent.settle() }
        .onChange(of: scope.slots.shown.simulators?.map(\.udid)) { _, udids in
            reconcile()
            path.removeAll { if case .simulator(let udid) = $0 { udids?.contains(udid) != true } else { false } }
        }
        .onChange(of: scope.slots.shown.jobs.map(\.id)) {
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

    private var shutDownShown: Binding<Bool> {
        Binding(get: { actions.shuttingDown != nil }, set: { if !$0 { actions.shuttingDown = nil } })
    }

    /// The list's question, only while no page covers it (the page asks its own).
    private var shutDownShownOnList: Binding<Bool> {
        Binding(get: { path.isEmpty && actions.shuttingDown != nil }, set: { if !$0 { actions.shuttingDown = nil } })
    }

    private func shutDownQuestion(isShown: Binding<Bool>) -> ShutDownQuestion {
        ShutDownQuestion(actions: actions, isShown: isShown)
    }

    private struct ShutDownQuestion: ViewModifier {
        let actions: SlotQueueActions
        let isShown: Binding<Bool>

        func body(content: Content) -> some View {
            content.confirmationDialog(
                Text(verbatim: actions.shuttingDown?.prompt.title ?? ""), isPresented: isShown, titleVisibility: .visible,
                presenting: actions.shuttingDown
            ) { request in
                Button("Shut Down", role: .destructive) { Task { await actions.confirmShutDown(request) } }
                    .accessibilityIdentifier("sim-shutdown-confirm")
                Button("Cancel", role: .cancel) {}
                    .accessibilityIdentifier("sim-shutdown-cancel")
            } message: { request in
                if let message = request.prompt.message { Text(verbatim: message) }
            }
        }
    }

    private func reconcile() { actions.reconcile(snapshot: scope.slots.shown, isLive: scope.slots.isLive) }

    private var simulators: SlotSimulatorSection? {
        let store = scope.store, icons = scope.projectIcons
        let owner: @MainActor (BootedSimulator) -> SlotSimulatorOwner? = {
            SlotSimulatorOwner.resolve($0, store: store, imageData: { icons.image(for: $0, token: $1) })
        }
        var section = SlotSimulatorSection(
            snapshot: scope.slots.shown, total: scope.slots.simulatorFootprint, owner: owner,
            support: SlotSimulatorSupport(peerVersion: store.link?.welcome.protocolVersion),
            onShowSession: { [showSimulator] device in
                if let session = device.sessionID { showSimulator(session, device.udid) }
            },
            onShutDown: { [actions] device in
                let user = owner(device)?.session
                Task { await actions.requestShutDown(device, usedBy: user) }
            },
            onKeep: { [actions] device in Task { await actions.keep(device) } })
        section?.showsRows = false
        section?.onOpen = { device in path.append(.simulator(udid: device.udid)) }
        return section
    }

    @ViewBuilder private var simulatorRows: some View {
        if let section = simulators {
            Section {
                // Each row ticks itself: a TimelineView around the ForEach would be ONE List cell holding every row.
                ForEach(section.simulators) { device in
                    SlotSimulatorRow(device, in: section)
                        // No destructive role: it would pull the row out before the question is answered.
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if section.support.shutDown {
                                Button("Shut Down") {
                                    let user = section.sessionName(of: device)
                                    Task { await actions.requestShutDown(device, usedBy: user) }
                                }
                                .tint(.red)
                            }
                            if section.support.keep {
                                Button("Keep") { Task { await actions.keep(device) } }
                                    .tint(.purple)
                            }
                        }
                }
            } header: {
                Text(verbatim: SlotSimulatorList.sectionTitle(count: section.simulators.count, cap: section.cap))
                    .monospacedDigit()
            } footer: {
                if let footer = SlotSimulatorList.footer(cap: section.cap) { Text(verbatim: footer) }
            }
        }
    }

    private var list: some View {
        let snapshot = scope.slots.shown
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
                    onOpen: { path.append(.job($0.id)) })
                    .simulators(simulators)
            } header: {
                Text(verbatim: BuildQueueSummary.text(for: snapshot, entries: scope.slotLinger.entries))
                    .monospacedDigit()
                    .accessibilityIdentifier("build-queue-summary")
            }
            simulatorRows
            recentRuns
        }
        .listStyle(.insetGrouped)
        // On the list, apart from the stop question's dialog on the stack.
        .modifier(shutDownQuestion(isShown: shutDownShownOnList))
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
                    let row = SlotRecentRunPresentation(run: run, sessionName: { scope.store.session($0)?.name }, now: context.date)
                    SlotRecentRunRow(row) { path.append(.job(run.jobID)) }
                }
            }
        } header: {
            Text("Recent runs")
        } footer: {
            Text("Tap a run for its output and progress.")
        }
    }
}
