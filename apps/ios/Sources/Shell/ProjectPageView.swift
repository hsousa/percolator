import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A project without a workspace (#892, ADR 0067: an older daemon, or one that couldn't be made): its Overview alone; the
/// gear opens the project's settings page in Settings (#1099). With one, Overview is a tab of `SessionWorkspace`.
struct ProjectPageView: View {
    let project: Project
    let host: HostConnection
    @Binding var scene: ClientSceneState
    let mergeQueue: MergeQueueScene
    let openSettings: () -> Void

    var body: some View {
        ProjectOverview(project: project, host: host, scene: $scene, mergeQueue: mergeQueue, reopen: nil, setup: nil)
            .navigationTitle(project.name)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Project Settings", systemImage: "gearshape", action: openSettings)
                        .accessibilityIdentifier("project-page-settings")
                }
            }
    }
}

/// What the Overview's setup cards do (#1383, #1731).
struct ProjectSetupActions {
    let setUp: @MainActor () async -> Void
    let dismiss: @MainActor () async -> Void
    let dismissChange: @MainActor (_ change: String) async -> Void
}

/// A project's Overview: the offer to set it up, details, counts, defaults, its merge queue, the workspace's closed chats with Reopen, archived
/// sessions with Restore.
struct ProjectOverview: View {
    let project: Project
    let host: HostConnection
    @Binding var scene: ClientSceneState
    let mergeQueue: MergeQueueScene?
    /// Brings a closed chat's tab back; nil without a workspace.
    let reopen: ((AgentID) async -> Void)?
    /// Nil without a workspace to open the chat in.
    let setup: ProjectSetupActions?
    /// Chats on their way back: Reopen asks once.
    @State private var reopening: Set<AgentID> = []

    /// Restores in flight (buttons disabled until the daemon answers) and refused ones, each shown on its session's row
    /// until that session's next restore or it leaves the history.
    @State private var restoreErrors = ArchivedRestoreErrors()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let store = host.store
        let model = ProjectPageModel(
            project: project, sessions: store.sidebarSessions.filter { $0.status != .archived } + store.archivedSessions, accounts: store.accounts,
            globalDefaults: store.defaultAccountIDs, landingApprovals: store.landingApprovals, workspace: store.workspace(of: project.id),
            providerName: { ProviderDisplay.name(for: store.providerInfo(for: $0)) }
        )
        List {
            if let setup, store.offersSetup(project) {
                Section { ProjectSetupCard(projectName: project.name, setUp: setup.setUp, dismiss: setup.dismiss) }
            }
            if let setup, let notice = store.setupNotice(project) {
                Section { ProjectSetupNoticeCard(notice: notice, review: setup.setUp, dismiss: setup.dismissChange) }
            }
            Section {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(verbatim: model.location)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("project-location")
                }
                LabeledContent("Live sessions") { Text(verbatim: model.liveSummary).accessibilityIdentifier("project-live") }
                if let worktrees = model.worktrees {
                    LabeledContent("Worktrees") { Text(verbatim: worktrees).accessibilityIdentifier("project-worktrees") }
                }
                LabeledContent("Defaults") { Text(verbatim: model.defaults).accessibilityIdentifier("project-defaults") }
            }
            if let mergeQueue {
                MergeQueueProjectSections(project: project, host: host, scene: mergeQueue) { scene.show($0, in: store) }
            }
            if let reopen, !model.closedChats.isEmpty {
                Section("Closed Chats") {
                    ForEach(model.closedChats) { closedChat($0, reopen: reopen) }
                }
            }
            Section {
                if model.history.isEmpty {
                    ContentUnavailableView(
                        "No Archived Sessions", systemImage: "archivebox",
                        description: Text("Sessions you archive in this project are listed here.")
                    )
                    .emptyStateFill()
                    .accessibilityIdentifier("project-history-empty")
                } else {
                    ForEach(model.history) { row in historyRow(row) }
                }
            } header: {
                // An id on a `Section` replaces its rows' ids: it goes on the header.
                Text("Archived Sessions").accessibilityIdentifier("project-history")
            }
        }
        .listStyle(.insetGrouped)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: store.offersSetup(project))
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: store.setupNotice(project))
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.history)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.closedChats)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: restoreErrors)
        .onChange(of: model.history.map(\.id), initial: true) { _, ids in restoreErrors.keep(only: Set(ids)) }
        .accessibilityIdentifier("project-page")
    }

    private func closedChat(_ chat: ProjectPageModel.ClosedChat, reopen: @escaping (AgentID) async -> Void) -> some View {
        let name = chat.name ?? ProviderDisplay.name(for: host.store.providerInfo(for: chat.provider))
        return HStack(spacing: Spacing.m) {
            Text(verbatim: name).lineLimit(2)
            Spacer(minLength: Spacing.s)
            Button("Reopen") {
                guard reopening.insert(chat.id).inserted else { return }
                Task {
                    await reopen(chat.id)
                    reopening.remove(chat.id)
                }
            }
            .buttonStyle(.bordered)
            .disabled(reopening.contains(chat.id))
            .accessibilityLabel("Reopen \(name)")
            .accessibilityIdentifier("project-reopen-chat-\(chat.id.description)")
        }
    }

    private func historyRow(_ row: ProjectPageModel.HistoryRow) -> some View {
        HStack(spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(verbatim: row.name)
                    .accessibilityIdentifier("project-history-row-\(row.id.description)")
                Text(row.lastActivityAt, format: .dateTime.month().day())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let error = restoreErrors[row.id] {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.statusWaiting)
                        .accessibilityIdentifier("project-restore-error-\(row.id.description)")
                        .transition(.opacity)
                }
            }
            Spacer(minLength: Spacing.s)
            Button("Restore") { restore(row.id) }
                .buttonStyle(.bordered)
                .disabled(restoreErrors.isRestoring(row.id))
                .accessibilityIdentifier("project-restore-\(row.id.description)")
        }
    }

    /// Unarchives the session; on success it opens (its group expanded), a refusal shows on its row.
    private func restore(_ id: SessionID) {
        guard !restoreErrors.start([id]).isEmpty else { return }
        let store = host.store
        let shownHost = scene.selectedHost
        Task {
            do {
                let restored = try await store.unarchiveSession(id)
                restoreErrors.finish(id, failure: nil)
                // Never select another host's session (the person switched meanwhile).
                if scene.selectedHost == shownHost {
                    scene.expandGroup(containing: restored, in: store.sidebar, projects: store.projects)
                    scene.selectedSession = restored.id
                }
            } catch {
                restoreErrors.finish(id, failure: ErrorMessage.text(for: error))
            }
        }
    }
}
