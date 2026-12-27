import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A project's page (#892, ADR 0020): pushed at compact width, the detail column at regular width. Overview (details,
/// counts, defaults, archived sessions with Restore); its gear opens the project's settings page in Settings (#1099).
struct ProjectPageView: View {
    let project: Project
    let host: HostConnection
    @Binding var scene: ClientSceneState
    let mergeQueue: MergeQueueScene
    /// Opens the project's settings page (#1099) in the Settings sheet.
    let openSettings: () -> Void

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
            MergeQueueProjectSections(project: project, host: host, scene: mergeQueue) { scene.selectedSession = $0 }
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
        .navigationTitle(model.title)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Project Settings", systemImage: "gearshape", action: openSettings)
                    .accessibilityIdentifier("project-page-settings")
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.history)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: restoreErrors)
        .onChange(of: model.history.map(\.id), initial: true) { _, ids in restoreErrors.keep(only: Set(ids)) }
        .accessibilityIdentifier("project-page")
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
