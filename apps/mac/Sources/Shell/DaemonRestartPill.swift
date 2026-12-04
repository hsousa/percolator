import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Mirrors `DaemonRestartPill.isShown` into `SceneModel.showsDaemonRestartPill`: this leaf, not `RootView`, observes the
/// drain, so the toolbar is rebuilt only when the pill comes or goes.
struct DaemonRestartPillTracker: View {
    @Environment(AppModel.self) private var app
    @Environment(SceneModel.self) private var scene

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: DaemonRestartPill.isShown(app.local.store), initial: true) { _, shown in
                scene.setShowsDaemonRestartPill(shown)
            }
    }
}

/// This Mac's daemon waits to restart (#494, #1248), or an older one could update: a toolbar pill, never a banner over
/// the window. It only opens `DaemonRestartPopoverAnchor`'s popover: a toolbar item is rebuilt when its content changes,
/// and a popover anchored on it closed with each drain update. Every window shows it, whatever host it shows.
struct DaemonRestartPill: View {
    @Environment(AppModel.self) private var app
    @Environment(SceneModel.self) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Whether the window's toolbar carries the pill at all (an empty item would still take a slot).
    static func isShown(_ store: DaemonStore) -> Bool {
        guard case .connected = store.connection else { return false }
        return store.drain != nil || store.olderDaemonUpdatePending
    }

    /// What the pill and its popover show; nil when nothing is pending.
    @MainActor static func presentation(_ store: DaemonStore) -> DaemonRestartPresentation? {
        guard case .connected = store.connection else { return nil }
        let drain = store.drain
        // Only the blocking sessions (#636): another session's update never re-runs the pill.
        let sessions = Dictionary(
            (drain?.blockers ?? []).compactMap { store.session($0.sessionID) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return DaemonRestartPresentation(
            drain: drain, olderDaemonUpdatePending: store.olderDaemonUpdatePending,
            olderDaemonDrainHolds: store.olderDaemonDrainHolds, staleExecutable: store.daemonExecutableStale, sessions: sessions
        )
    }

    var body: some View {
        let presentation = Self.presentation(app.local.store)
        Group {
            if let presentation {
                Button { scene.showsDaemonRestartPopover.toggle() } label: { label(presentation) }
                    .help(presentation.summary)
                    .accessibilityLabel(presentation.title)
                    .accessibilityIdentifier("daemon-restart-pill")
                    .transition(.opacity)
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: presentation)
    }

    private func label(_ presentation: DaemonRestartPresentation) -> some View {
        HStack(spacing: Spacing.s) {
            if presentation.showsSpinner {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "arrow.clockwise.circle")
            }
            Text(presentation.title)
        }
    }
}

/// Where the pill's popover hangs: a point at the top centre of the detail column, under the `.status` pill, outside the
/// detail's `.id` so neither a drain update nor a toolbar rebuild removes it.
struct DaemonRestartPopoverAnchor: View {
    @Environment(SceneModel.self) private var scene

    var body: some View {
        @Bindable var scene = scene
        Color.clear
            .frame(width: 1, height: 1)
            .accessibilityHidden(true)
            .popover(isPresented: $scene.showsDaemonRestartPopover, arrowEdge: .top) { DaemonRestartPopover() }
    }
}

/// The busy sessions (open one, stop its turn), the hold toggle, Restart Now and Cancel (`DaemonRestartPresentation`
/// decides what shows). Reads the live presentation: it stays open while the drain changes.
private struct DaemonRestartPopover: View {
    @Environment(AppModel.self) private var app
    @Environment(SceneModel.self) private var scene

    var body: some View {
        if let presentation = DaemonRestartPill.presentation(app.local.store) {
            content(presentation)
        }
    }

    private func content(_ presentation: DaemonRestartPresentation) -> some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text(presentation.summary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("daemon-restart-summary")
            if let note = presentation.note {
                Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !presentation.rows.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    ForEach(presentation.rows) { row in rowView(row) }
                    if presentation.moreCount > 0 {
                        Text("and \(presentation.moreCount) more").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            if let hold = presentation.hold {
                Toggle(DaemonRestartPresentation.Hold.title, isOn: Binding(get: { hold.isOn }, set: { on in run { try await app.local.store.setDrainHold(on) } }))
                    .help(DaemonRestartPresentation.Hold.help)
                    .accessibilityIdentifier("daemon-restart-hold")
            }
            if !presentation.actions.isEmpty {
                HStack {
                    Spacer()
                    ForEach(presentation.actions, id: \.title) { action in actionButton(action) }
                }
            }
        }
        .padding(Spacing.l)
        .frame(width: 360)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("daemon-restart-popover")
    }

    private func rowView(_ row: DaemonRestartPresentation.Row) -> some View {
        HStack(spacing: Spacing.m) {
            Button {
                scene.show(HostSession(host: app.local.ref, session: row.sessionID))
                scene.showsDaemonRestartPopover = false
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(row.name).lineLimit(1)
                    Text(row.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Open this session")
            .accessibilityIdentifier("daemon-restart-open-\(row.sessionID.local)")
            if let agent = row.stopAgent {
                Button("Stop") { run { try await interrupt(agent) } }
                    .help("Stop this session's turn")
                    .accessibilityIdentifier("daemon-restart-stop-\(row.sessionID.local)")
            }
        }
    }

    @ViewBuilder private func actionButton(_ action: DaemonRestartPresentation.Action) -> some View {
        let store = app.local.store
        switch action {
        case .cancel:
            Button(action.title) { run { try await store.cancelDrain() } }
                .accessibilityIdentifier("daemon-restart-cancel")
        case .restartWhenIdle:
            // A daemon that predates the hold flag ignores it and holds (the note says so).
            Button(action.title) { run { try await store.shutdownDaemon(restart: true, whenIdle: true, holdNewWork: false) } }
                .help("Restart the daemon once its agents are idle.")
                .accessibilityIdentifier("daemon-restart-when-idle")
        case .stopNow:
            let restart = store.drain?.action != .quit
            Button(action.title, role: .destructive) { run { try await store.shutdownDaemon(restart: restart) } }
                .help("Stop now: running turns and background tasks end, and agents continue them after the restart.")
                .accessibilityIdentifier("daemon-restart-now")
        }
    }

    private func interrupt(_ agent: AgentID) async throws {
        guard let client = app.local.store.client else { throw ClientError.connectionClosed }
        try await client.interrupt(agent)
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await work() } catch { scene.errorMessage = ErrorMessage.text(for: error) }
        }
    }
}
