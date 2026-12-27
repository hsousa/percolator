import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What the merge queue's line and page need from the shell (#1593): its log sheet and its alert.
struct MergeQueueScene: Sendable {
    let showProject: @MainActor @Sendable (ProjectID) -> Void
    let showLog: @MainActor @Sendable (MergeQueueLogRequest) -> Void
    let showError: @MainActor @Sendable (String) -> Void
    let archive: @MainActor @Sendable (SessionID) -> Void
}

extension EnvironmentValues {
    @Entry var mergeQueueScene: MergeQueueScene?
}

/// The merge queue's requests from one scene, the Mac's `WorkspaceActions.mergeQueue`: a refusal shows in the shell's
/// alert. Views and words: PercolatorUI `MergeQueue/`.
@MainActor struct MergeQueueSceneActions {
    let store: DaemonStore
    let scene: MergeQueueScene

    /// What `session`'s agents show; empty on a host without merge queues.
    func surface(of session: SessionID, offersArchive: Bool) -> AgentMergeQueue {
        guard store.supportsMergeQueue else { return AgentMergeQueue() }
        let archive: @MainActor () -> Void = { [scene] in scene.archive(session) }
        return AgentMergeQueue(
            landing: store.queuedLanding(of: session), consent: store.mergeConsent(for: session),
            onAnswer: { [weak store] pending, answer in try await store?.answerMergeConsent(pending, answer) },
            drafts: store.mergeConsentDrafts,
            onLog: { [weak store, scene] landing in
                scene.showLog(MergeQueueLogRequest(project: landing.projectID, entry: landing.id, title: store?.session(session)?.name ?? ""))
            },
            onRemove: remove,
            onKeepSession: { landing in send { try await $0.setArchiveWhenLanded(landing.sessionID, false) } },
            onShowQueue: { [scene] in scene.showProject($0.projectID) },
            onLanding: { [weak store, scene] in scene.showLog(MergeQueueLogRequest($0, title: store?.session(session)?.name ?? "")) },
            onArchive: offersArchive ? archive : nil
        )
    }

    /// What `project`'s page does.
    func page(of project: ProjectID, open: @escaping @MainActor (SessionID) -> Void) -> MergeQueueActions {
        MergeQueueActions(
            open: open, log: scene.showLog, remove: remove,
            pause: { send { try await $0.pauseMergeQueue(project) } },
            resume: { send { try await $0.resumeMergeQueue(project) } },
            updateFolder: { force in await send { try await $0.updateProjectFolder(project, force: force) }.value })
    }

    private func remove(_ landing: SessionLanding) { send { try await $0.removeFromMergeQueue(landing) } }

    @discardableResult
    private func send(_ request: @escaping @MainActor (DaemonStore) async throws -> Void) -> Task<Void, Never> {
        Task { [store, scene] in
            do { try await request(store) } catch { scene.showError(ErrorMessage.text(for: error)) }
        }
    }
}

/// The project's merge queue on its page, hidden until first used. A view of its own: a queue's change re-runs only it.
struct MergeQueueProjectSections: View {
    let project: Project
    let host: HostConnection
    let scene: MergeQueueScene
    let open: @MainActor (SessionID) -> Void
    /// The glyphs follow the text size, as the sessions list's.
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 100

    var body: some View {
        let store = host.store
        let queue = store.supportsMergeQueue ? store.mergeQueue(of: project.id) : nil
        if MergeQueueSectionModel.shows(queue), let model = MergeQueueSectionModel(queue: queue, sessionName: { store.session($0)?.name }) {
            if let pending = store.mergeConsent(in: project.id), store.session(pending.request.sessionID)?.agents.isEmpty != false {
                // Nothing else can ask: the session that submitted has no agent whose transcript shows the card.
                Section {
                    MergeQueueConsentPanel(pending: pending, hostName: host.name, drafts: store.mergeConsentDrafts) { [weak store] in
                        try await store?.answerMergeConsent($0, $1)
                    }
                    .id(pending.id)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
            MergeQueueSections(model: model, actions: MergeQueueSceneActions(store: store, scene: scene).page(of: project.id, open: open))
                .environment(\.sidebarGeometry, .touch(scale: textScale / 100))
        }
    }
}

/// A landing's details as a sheet (#1607), read-only: a step, commits or a build push their own screen. Id
/// `merge-queue-log-done`; the rest `MergeQueueLogView`'s.
struct MergeQueueLogSheet: View {
    let scope: HostScope?
    /// Closes the sheet on a build's session.
    let showSession: (SessionID) -> Void
    @State private var model: MergeQueueLogModel
    @State private var path: [LandingRoute] = []
    @Environment(\.dismiss) private var dismiss

    init(request: MergeQueueLogRequest, store: DaemonStore, scope: HostScope?, showSession: @escaping (SessionID) -> Void) {
        self.scope = scope
        self.showSession = showSession
        _model = State(initialValue: MergeQueueLogModel(request: request, store: store))
    }

    var body: some View {
        NavigationStack(path: $path) {
            MergeQueueLogView(model: model)
                .navigationTitle("Landing")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { done }
                .navigationDestination(for: LandingRoute.self) { route in
                    if case .build(let job) = route {
                        if let scope {
                            SlotJobScreen(jobID: job, scope: scope, actions: nil, openJob: { path.append(.build($0)) }, showSession: showSession)
                        }
                    } else {
                        LandingRouteView(route: route, model: model).navigationBarTitleDisplayMode(.inline).toolbar { done }
                    }
                }
        }
        // Here: a pushed screen ends the list's own tasks.
        .task { await model.follow() }
        .presentationSizing(.page)
        .presentationDetents([.medium, .large])
    }

    private var done: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }.accessibilityIdentifier("merge-queue-log-done")
        }
    }
}
