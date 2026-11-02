import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The helper's popover: what is waiting for you and what is running, each a button that opens the session in the
/// app; the build/test queue's line (`2 running · 3 waiting`, omitted while idle) opening its list (read-only but for
/// Run next: an extra's window can't host a confirmation, and Cancel lives in the app's popover); then Open Percolator and the daemon's Restart and Quit (each asks first). While This Mac's daemon isn't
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
    @State private var showsQueue = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                queue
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
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: showsQueue)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.queueLine == nil)
        .padding(Spacing.l)
        .frame(width: 280, alignment: .leading)
    }

    @ViewBuilder
    private var queue: some View {
        if let line = model.queueLine {
            Button { showsQueue.toggle() } label: {
                HStack(spacing: Spacing.s) {
                    Image(systemName: "hammer").foregroundStyle(.secondary)
                    Text(verbatim: line).monospacedDigit()
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showsQueue ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("menu-bar-slots")
            .accessibilityValue(showsQueue ? "expanded" : "collapsed")
            .transition(.opacity)
            if showsQueue {
                ScrollView {
                    SlotQueueList(
                        snapshot: model.slots.snapshot,
                        onRunNext: { job in Task { await model.runNext(job) } },
                        onCancel: nil
                    )
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 240)
                .transition(.opacity)
            }
        }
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
                        badge: entry.row.badge,
                        runningTasks: entry.row.runningTasks)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
