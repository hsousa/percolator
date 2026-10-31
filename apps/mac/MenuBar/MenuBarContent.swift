import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The helper's popover: what is waiting for you and what is running, each a button that opens the session in the
/// app; then Open Percolator and the daemon's Restart and Quit (each asks first). While This Mac's daemon isn't
/// connected the rows are hidden (they would be stale) and the state shows instead.
struct MenuBarContent: View {
    private struct Entry: Identifiable {
        /// "<project> · <session>", "<project> · Home" for the home.
        let label: String
        let row: SidebarModel.Row
        var id: SessionID { row.id }
    }

    let model: MenuBarHelperModel
    let opener: AppOpener

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            if model.isConnected {
                let summary = model.summary
                let waiting = entries(in: summary, badge: .waiting)
                let running = entries(in: summary, badge: .running)
                if waiting.isEmpty && running.isEmpty {
                    Text("Nothing running").foregroundStyle(.secondary)
                }
                group("Waiting for you", waiting)
                group("Running", running)
            } else {
                Text(model.mismatchText ?? String(localized: "Reconnecting…")).foregroundStyle(.secondary)
            }
            Divider()
            Button("Open Percolator") { opener.openApp() }
            // Each asks first (an alert, run modally: the extra's window can't host a SwiftUI one).
            Button("Restart Daemon…") { Task { await model.restartDaemon() } }
                .accessibilityIdentifier("restart-daemon")
            Button("Quit Daemon…") { Task { await model.quitDaemon() } }
                .accessibilityIdentifier("quit-daemon")
        }
        .padding(Spacing.l)
        .frame(width: 280, alignment: .leading)
    }

    private func entries(in summary: SidebarModel, badge: SidebarModel.Badge) -> [Entry] {
        summary.sections.flatMap { section in
            section.rows(with: badge).map { Entry(label: section.attentionLabel(for: $0), row: $0) }
        }
    }

    @ViewBuilder
    private func group(_ title: LocalizedStringKey, _ entries: [Entry]) -> some View {
        if !entries.isEmpty {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(entries) { entry in
                Button {
                    opener.open(session: entry.row.id)
                } label: {
                    SessionRow(
                        name: entry.label, kind: entry.row.kind,
                        badge: entry.row.badge, sharedWorkspace: false, isArchived: false,
                        runningTasks: entry.row.runningTasks)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
