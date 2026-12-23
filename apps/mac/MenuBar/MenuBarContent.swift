import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The helper's popover (#210): the status line (daemon version and protocol; reconnecting; mismatch), what is waiting
/// and what is running (each row opens the session in the app), low disk space (#806: only while a watched volume is
/// below `disk.lowSpace`; opens the app), the build/test queue line (omitted while idle; opens
/// its list, read-only but for Run next: an extra's window can't host a confirmation; a clicked job opens its window in
/// the app), then Open Percolator and the
/// daemon's Restart and Quit (each asks first). While This Mac's daemon isn't connected the rows are hidden (they would
/// be stale). Everything that appears or goes animates through `Motion.toggle`.
struct MenuBarContent: View {
    private struct Entry: Identifiable {
        /// "<project> · <session>", "<project> · Home" for the home (the accessibility label).
        let label: String
        let parts: (project: String, session: String)
        let row: SidebarModel.Row
        let icon: PercolatorUI.ProjectIcon
        let tint: String?
        var id: SessionID { row.id }
    }

    let model: MenuBarHelperModel
    let opener: AppOpener
    @State private var showsQueue = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let animation = Motion.toggle(reduceMotion: reduceMotion)
        let summary = model.summary
        let waiting = model.isConnected ? entries(in: summary, badge: .waiting) : []
        let running = model.isConnected ? entries(in: summary, badge: .running) : []
        VStack(alignment: .leading, spacing: 0) {
            MenuBarStatusView(line: model.statusLine)
            if model.isConnected {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    VStack(alignment: .leading, spacing: 0) {
                        if waiting.isEmpty && running.isEmpty { emptyState }
                        group("Waiting for you", waiting, now: context.date)
                        group("Running", running, now: context.date)
                    }
                }
                .transition(.opacity)
                lowSpace
                queue
            }
            Divider().padding(.vertical, Spacing.s)
            Button("Open Percolator") { opener.openApp() }
                .buttonStyle(MenuRowButtonStyle())
                .accessibilityIdentifier("menu-bar-open")
            // Each asks first (an alert, run modally: the extra's window can't host a SwiftUI one).
            Button("Restart Daemon…") { Task { await model.restartDaemon() } }
                .buttonStyle(MenuRowButtonStyle())
                .accessibilityIdentifier("restart-daemon")
            Button("Quit Daemon…") { Task { await model.quitDaemon() } }
                .buttonStyle(MenuRowButtonStyle(isDestructive: true))
                .accessibilityIdentifier("quit-daemon")
            Spacer().frame(height: Spacing.s)
        }
        .animation(animation, value: model.statusLine)
        .animation(animation, value: model.isConnected)
        .animation(animation, value: (waiting + running).map(\.id))
        .animation(animation, value: showsQueue)
        .animation(animation, value: model.queueLine == nil)
        .animation(animation, value: model.lowSpaceLine == nil)
        .frame(width: 300, alignment: .leading)
    }

    private var emptyState: some View {
        VStack(spacing: Spacing.s) {
            Image(systemName: "cup.and.saucer").font(.system(size: 28)).foregroundStyle(.tertiary)
            Text("Nothing running").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.xl)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("menu-bar-empty")
        .transition(.opacity)
    }

    /// While a watched volume is below `disk.lowSpace` (#806): its free space; opens Percolator, where the project's
    /// Disk section reclaims (#805).
    @ViewBuilder
    private var lowSpace: some View {
        if let line = model.lowSpaceLine {
            Divider().padding(.vertical, Spacing.s).transition(.opacity)
            Button { opener.openApp() } label: {
                LowSpaceRowContent(line: line)
            }
            .buttonStyle(MenuRowButtonStyle())
            .accessibilityLabel(model.lowSpaceLabel)
            .accessibilityIdentifier("menu-bar-low-space")
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var queue: some View {
        if let line = model.queueLine {
            Divider().padding(.vertical, Spacing.s).transition(.opacity)
            Button { showsQueue.toggle() } label: {
                QueueRowContent(line: line, expanded: showsQueue)
            }
            .buttonStyle(MenuRowButtonStyle())
            .accessibilityIdentifier("menu-bar-slots")
            .accessibilityValue(showsQueue ? "expanded" : "collapsed")
            .transition(.opacity)
            if showsQueue {
                // Jobs and simulators each scroll on their own within the list's cap.
                SlotQueueList(
                    pools: model.slots.shown.pools,
                    entries: SlotQueueEntry.live(model.slots.shown.jobs),
                    sessionName: { model.store.session($0)?.name },
                    projectTile: { [store = model.store] job in
                        SlotProjectTile.resolve(
                            job: job, sessionProject: job.sessionID.flatMap { store.session($0)?.projectID }, projects: store.projects)
                    },
                    onRunNext: { job in Task { await model.runNext(job) } },
                    onCancel: nil,
                    onOpen: { job in opener.open(slotJob: job.id) },
                    maxListHeight: BuildQueueSummary.listMaxHeight
                )
                .simulators(simulators)
                .menuInset()
                .padding(.vertical, Spacing.s)
                .transition(.opacity)
            }
        }
    }

    private var simulators: SlotSimulatorSection? {
        let model = model, opener = opener
        let owner: @MainActor (BootedSimulator) -> SlotSimulatorOwner? = { SlotSimulatorOwner.resolve($0, store: model.store) }
        return SlotSimulatorSection(
            snapshot: model.slots.shown, total: model.slots.simulatorFootprint, owner: owner,
            support: SlotSimulatorSupport(peerVersion: model.store.link?.welcome.protocolVersion),
            onShowSession: { device in
                Task { await model.showInSession(device) { opener.open(session: $0, simulator: $1) } }
            },
            onShutDown: { device in
                let user = owner(device)?.session
                Task { await model.shutDown(device, usedBy: user) }
            },
            onKeep: { device in Task { await model.keep(device) } })
    }

    private func entries(in summary: SidebarModel, badge: SidebarModel.Badge) -> [Entry] {
        summary.sections.flatMap { section in
            let settings = model.store.projects.first { $0.id == section.id }?.settings
            return section.rows(with: badge).map {
                Entry(
                    label: section.attentionLabel(for: $0), parts: section.attentionParts(for: $0), row: $0,
                    icon: PercolatorUI.ProjectIcon(resolved: settings?.effectiveIcon), tint: ProjectTint.shown(settings))
            }
        }
    }

    @ViewBuilder
    private func group(_ title: LocalizedStringKey, _ entries: [Entry], now: Date) -> some View {
        if !entries.isEmpty {
            Text(title)
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .menuInset()
                .padding(.top, Spacing.m).padding(.bottom, Spacing.xs)
                .transition(.opacity)
            ForEach(entries) { entry in
                MenuBarSessionRow(
                    label: entry.label, parts: entry.parts, presentation: MenuBarRowPresentation(row: entry.row, now: now),
                    icon: entry.icon, tint: entry.tint, action: { opener.open(session: entry.row.id) },
                    id: entry.row.id)
                    .transition(.opacity)
            }
        }
    }
}

/// The queue line's content: icons follow the row's highlight like `MenuBarSessionRow`'s do; the text inherits the
/// row's foreground.
private struct QueueRowContent: View {
    let line: String
    let expanded: Bool
    @Environment(\.menuRowHighlighted) private var highlighted

    var body: some View {
        let secondary = highlighted ? Color.white.opacity(0.8) : Color.secondary
        HStack(spacing: Spacing.s) {
            Image(systemName: "hammer").foregroundStyle(secondary)
            Text(verbatim: line).monospacedDigit()
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .imageScale(.small)
                .foregroundStyle(secondary)
                .rotationEffect(.degrees(expanded ? 90 : 0))
        }
        .contentShape(Rectangle())
    }
}

/// The low-space row's content: the warning glyph keeps its colour unless the row is highlighted.
private struct LowSpaceRowContent: View {
    let line: String
    @Environment(\.menuRowHighlighted) private var highlighted

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .symbolRenderingMode(highlighted ? .monochrome : .multicolor)
                .foregroundStyle(highlighted ? Color.white : Color.orange)
            Text(verbatim: line).monospacedDigit()
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}
