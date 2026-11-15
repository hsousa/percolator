import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The Home tab of a project's home session: the project's details (read-only; Edit in Settings opens the project's
/// Settings tab) and its archived sessions (`HomeModel.history`), each restorable or openable read-only.
/// Built from `store.archivedSessions` and the home session (#636): a live session's update never re-runs it.
struct HomeSurface: View {
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @State private var sortOrder = [KeyPathComparator(\HomeModel.HistoryRow.lastActivityAt, order: .reverse)]
    @State private var selection = Set<SessionID>()
    /// Restores in flight: their buttons are disabled until the daemon answers.
    @State private var restoring = Set<SessionID>()
    /// Refused restores, each shown on its session's row until that session's next restore or it leaves the history.
    @State private var restoreErrors = HomeRestoreErrors()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let store = host.store
        if let project = store.projects.first(where: { $0.id == session.projectID }) {
            let model = HomeModel(
                project: project, sessions: store.archivedSessions + [project.homeSessionID.flatMap(store.session)].compactMap(\.self),
                accountName: { AccountDisplay.label(for: $0, in: store.accounts) },
                trust: host.trust.status(for: project.id)?.state
            )
            Form {
                details(model)
                history(model)
            }
            .formStyle(.grouped)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.history)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: restoreErrors)
            .onChange(of: model.history.map(\.id), initial: true) { _, ids in restoreErrors.keep(only: Set(ids)) }
            .task(id: project.id) { await host.trust.refresh(project.id) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home-surface")
        } else {
            ContentUnavailableView("No Project", systemImage: "questionmark.folder")
                .accessibilityIdentifier("home-surface")
        }
    }

    private func details(_ model: HomeModel) -> some View {
        Section {
            ForEach(model.details, id: \.key) { detail in
                LabeledContent(detail.label) {
                    // Keyed by its text: a grouped Form's accessibility copy would otherwise keep the first value.
                    Text(verbatim: detail.value)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(detail.value)
                        .accessibilityIdentifier("home-detail-\(detail.key.rawValue)")
                        .id(detail.value)
                }
            }
            HStack {
                Spacer()
                Button("Edit in Settings") { editInSettings() }
                    .accessibilityIdentifier("home-edit-settings")
            }
        } header: {
            Text("Details").accessibilityIdentifier("home-details")
        }
    }

    private func history(_ model: HomeModel) -> some View {
        Section("History") {
            if model.history.isEmpty {
                ContentUnavailableView(
                    "No Archived Sessions", systemImage: "archivebox",
                    description: Text("Sessions you archive in this project are listed here.")
                )
                .accessibilityIdentifier("home-history-empty")
                .transition(.opacity)
            } else {
                historyTable(model.history.sorted(using: sortOrder))
                    .transition(.opacity)
            }
        }
    }

    private func historyTable(_ rows: [HomeModel.HistoryRow]) -> some View {
        let order = rows.map(\.id)
        return Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { row in
                HStack(spacing: Spacing.m) {
                    Text(verbatim: row.name)
                        .accessibilityIdentifier("home-history-row-\(row.id.description)")
                    if let error = restoreErrors[row.id] {
                        // The refusal on its own row; keyed by its text (a grouped Form's accessibility copy keeps its first value).
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.statusWaiting)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(error)
                            .accessibilityIdentifier("home-restore-error-\(row.id.description)")
                            .id(error)
                            .transition(.opacity)
                    }
                }
            }
            TableColumn("Branch", value: \.branchLabel) { row in
                Text(verbatim: row.branchLabel).foregroundStyle(.secondary)
            }
            TableColumn("Last Active", value: \.lastActivityAt) { row in
                Text(row.lastActivityAt, format: .dateTime)
            }
            TableColumn("Restore") { row in
                Button("Restore") { restore([row.id], order: order) }
                    .controlSize(.small)
                    .disabled(restoring.contains(row.id))
                    .help("Restore \(row.name) to the sidebar")
                    .accessibilityIdentifier("home-restore-\(row.id.description)")
            }
            .width(min: 70, ideal: 80, max: 100)
        }
        // A Table's selection context menu doesn't carry its items' accessibility ids (they read `menuAction:`):
        // UI tests find Open/Restore by title in the menu under `home-history`.
        .contextMenu(forSelectionType: SessionID.self) { ids in
            if !ids.isEmpty {
                Button("Open") { open(ids) }
                    .disabled(ids.count != 1)
                Button("Restore") { restore(ids, order: order) }
                    .disabled(!restoring.isDisjoint(with: ids))
            }
        } primaryAction: { ids in
            open(ids)
        }
        // Its own scroll view inside the Form: a fixed height keeps the Form's layout stable.
        .frame(minHeight: 220, idealHeight: 280)
        .accessibilityIdentifier("home-history")
    }

    // MARK: Actions

    private func editInSettings() {
        let actions = WorkspaceActions(store: host.store, scene: scene)
        Task { await actions.openSettings(in: session) }
    }

    /// Opens one archived session (its read-only transcript, as the window shows any archived session).
    private func open(_ ids: Set<SessionID>) {
        guard ids.count == 1, let id = ids.first else { return }
        scene.selectedSessionID = id
    }

    /// Restores each session in the table's order (`order`), so the last row restored ends up selected
    /// (`WorkspaceActions.restore` selects each); a refusal shows on its row.
    private func restore(_ ids: Set<SessionID>, order: [SessionID]) {
        let pending = ids.subtracting(restoring)
        guard !pending.isEmpty else { return }
        restoreErrors.start(pending)
        restoring.formUnion(pending)
        let actions = WorkspaceActions(store: host.store, scene: scene)
        let ordered = order.filter(pending.contains)
            + pending.filter { !order.contains($0) }.sorted { $0.description < $1.description }
        Task {
            for id in ordered {
                let failure = await actions.restore(id)
                restoreErrors.finish(id, failure: failure)
                restoring.remove(id)
            }
        }
    }
}

private extension HomeModel.HistoryRow {
    /// The branch as the table shows and sorts it: empty for a root session or a detached HEAD.
    var branchLabel: String { branch ?? "" }
}
