import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The extra's popover: what is waiting for you and what is running, each a button that jumps to the session.
struct MenuBarContent: View {
    private struct Entry: Identifiable {
        let project: String
        let row: SidebarModel.Row
        var id: SessionID { row.id }
    }

    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let summary = app.summary
        let waiting = entries(in: summary, badge: .waiting)
        let running = entries(in: summary, badge: .running)
        VStack(alignment: .leading, spacing: Spacing.m) {
            if waiting.isEmpty && running.isEmpty {
                Text("Nothing running").foregroundStyle(.secondary)
            }
            group("Waiting for you", waiting)
            group("Running", running)
            Divider()
            Button("Open Percolator") { app.bringWindowToFront(openWindow: openWindow) }
            // Asks first (an alert, run modally: the extra's window can't host a SwiftUI one).
            Button("Restart Daemon") { Task { await app.restartDaemon() } }
                .accessibilityIdentifier("restart-daemon")
            Button("Quit Percolator") { NSApp.terminate(nil) }
        }
        .padding(Spacing.l)
        .frame(width: 280, alignment: .leading)
    }

    private func entries(in summary: SidebarModel, badge: SidebarModel.Badge) -> [Entry] {
        summary.sections.flatMap { section in
            section.rows.filter { $0.badge == badge }.map { Entry(project: section.name, row: $0) }
        }
    }

    @ViewBuilder
    private func group(_ title: LocalizedStringKey, _ entries: [Entry]) -> some View {
        if !entries.isEmpty {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(entries) { entry in
                Button {
                    // The menu bar extra summarises This Mac only.
                    app.requestSelection(host: .local, session: entry.row.id)
                    app.bringWindowToFront(openWindow: openWindow)
                } label: {
                    SessionRow(
                        name: "\(entry.project) · \(entry.row.name)", kind: entry.row.kind,
                        badge: entry.row.badge, sharedWorkspace: false, isArchived: false,
                        runningTasks: entry.row.runningTasks)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
