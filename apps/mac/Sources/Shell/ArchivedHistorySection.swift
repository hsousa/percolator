import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A project's archived sessions as a `Form` section (`ProjectPageModel.history`): each restorable or openable
/// read-only. Shown by the project page's Overview (#892) and, until the home goes (#893), the Home tab. Ids are
/// `<idPrefix>-history`, `-history-empty`, `-history-row-<id>`, `-restore-<id>`, `-restore-error-<id>`.
struct ArchivedHistorySection: View {
    let rows: [ProjectPageModel.HistoryRow]
    let scene: SceneModel
    let host: HostScope
    /// "home" on the Home tab, "project" on the project page.
    let idPrefix: String
    var title: LocalizedStringKey = "History"
    @State private var sortOrder = [KeyPathComparator(\ProjectPageModel.HistoryRow.lastActivityAt, order: .reverse)]
    @State private var selection = Set<SessionID>()
    /// Restores in flight (buttons disabled until the daemon answers) and refused ones, each shown on its session's row
    /// until that session's next restore or it leaves the history.
    @State private var restoreErrors = HomeRestoreErrors()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Section(title) {
            if rows.isEmpty {
                ContentUnavailableView(
                    "No Archived Sessions", systemImage: "archivebox",
                    description: Text("Sessions you archive in this project are listed here.")
                )
                .accessibilityIdentifier("\(idPrefix)-history-empty")
                .transition(.opacity)
            } else {
                historyTable(rows.sorted(using: sortOrder))
                    .transition(.opacity)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: rows)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: restoreErrors)
        .onChange(of: rows.map(\.id), initial: true) { _, ids in restoreErrors.keep(only: Set(ids)) }
    }

    private func historyTable(_ rows: [ProjectPageModel.HistoryRow]) -> some View {
        let order = rows.map(\.id)
        return Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { row in
                HStack(spacing: Spacing.m) {
                    Text(verbatim: row.name)
                        .accessibilityIdentifier("\(idPrefix)-history-row-\(row.id.description)")
                    if let error = restoreErrors[row.id] {
                        // The refusal on its own row; keyed by its text (a grouped Form's accessibility copy keeps its first value).
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.statusWaiting)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(error)
                            .accessibilityIdentifier("\(idPrefix)-restore-error-\(row.id.description)")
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
                    .disabled(restoreErrors.isRestoring(row.id))
                    .help("Restore \(row.name) to the sidebar")
                    .accessibilityIdentifier("\(idPrefix)-restore-\(row.id.description)")
            }
            .width(min: 70, ideal: 80, max: 100)
        }
        // A Table's selection context menu doesn't carry its items' accessibility ids (they read `menuAction:`):
        // UI tests find Open/Restore by title in the menu under `<idPrefix>-history`.
        .contextMenu(forSelectionType: SessionID.self) { ids in
            if !ids.isEmpty {
                Button("Open") { open(ids) }
                    .disabled(ids.count != 1)
                Button("Restore") { restore(ids, order: order) }
                    .disabled(restoreErrors.isRestoring(any: ids))
            }
        } primaryAction: { ids in
            open(ids)
        }
        // Its own scroll view inside the Form: a fixed height keeps the Form's layout stable.
        .frame(minHeight: 220, idealHeight: 280)
        .accessibilityIdentifier("\(idPrefix)-history")
    }

    /// Opens one archived session (its read-only transcript, as the window shows any archived session).
    private func open(_ ids: Set<SessionID>) {
        guard ids.count == 1, let id = ids.first else { return }
        scene.selectedSessionID = id
    }

    /// Restores each session in the table's order (`order`), so the last row restored ends up selected
    /// (`WorkspaceActions.restore` selects each); a refusal shows on its row.
    private func restore(_ ids: Set<SessionID>, order: [SessionID]) {
        let pending = restoreErrors.start(ids)
        guard !pending.isEmpty else { return }
        let actions = WorkspaceActions(store: host.store, scene: scene)
        let ordered = order.filter(pending.contains)
            + pending.filter { !order.contains($0) }.sorted { $0.description < $1.description }
        Task {
            for id in ordered {
                let failure = await actions.restore(id)
                restoreErrors.finish(id, failure: failure)
            }
        }
    }
}

private extension ProjectPageModel.HistoryRow {
    /// The branch as the table shows and sorts it: empty for a root session or a detached HEAD.
    var branchLabel: String { branch ?? "" }
}
