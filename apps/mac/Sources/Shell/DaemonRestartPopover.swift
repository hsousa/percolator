import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

extension DaemonRestartPresentation {
    /// This Mac's daemon waits to restart (#494, #1248), or an older one could update; nil when nothing is pending. Every
    /// window says so, whatever host it shows.
    @MainActor static func pending(_ store: DaemonStore) -> DaemonRestartPresentation? {
        guard case .connected = store.connection else { return nil }
        let drain = store.drain
        // Only the blocking sessions (#636): another session's update never re-runs the notice.
        let sessions = Dictionary(
            (drain?.blockers ?? []).compactMap { store.session($0.sessionID) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return DaemonRestartPresentation(
            drain: drain, olderDaemonUpdatePending: store.olderDaemonUpdatePending,
            olderDaemonDrainHolds: store.olderDaemonDrainHolds, staleExecutable: store.daemonExecutableStale, sessions: sessions
        )
    }
}

/// What the notice's and the popover's buttons do; a refusal is the window's alert.
@MainActor struct DaemonRestartActions {
    let store: DaemonStore
    let scene: SceneModel

    func perform(_ action: DaemonRestartPresentation.Action) {
        run { [store] in
            switch action {
            case .cancel: try await store.cancelDrain()
            // A daemon that predates the hold flag ignores it and holds (the note says so).
            case .restartWhenIdle: try await store.shutdownDaemon(restart: true, whenIdle: true, holdNewWork: false)
            case .stopNow: try await store.shutdownDaemon(restart: store.drain?.action != .quit)
            }
        }
    }

    func run(_ work: @escaping @MainActor () async throws -> Void) {
        Task { [scene] in
            do { try await work() } catch { scene.errorMessage = ErrorMessage.text(for: error) }
        }
    }
}

/// Where the popover hangs: under the notice's Details… button; without it (another notice took the place) from the
/// middle of the notices' edge, so an open popover never closes for that.
struct DaemonRestartPopoverAnchor: View {
    let anchor: Anchor<CGRect>?
    @Environment(SceneModel.self) private var scene

    var body: some View {
        @Bindable var scene = scene
        GeometryReader { proxy in
            let frame = anchor.map { proxy[$0] } ?? CGRect(x: proxy.size.width / 2, y: proxy.size.height, width: 1, height: 1)
            Color.clear
                .frame(width: frame.width, height: frame.height)
                .popover(isPresented: $scene.showsDaemonRestartPopover, arrowEdge: .bottom) { DaemonRestartPopover() }
                .position(x: frame.midX, y: frame.midY)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The busy sessions (open one, stop its turn), the hold toggle, Restart Now and Cancel (`DaemonRestartPresentation`
/// decides what shows). Reads the live presentation: it stays open while the drain changes.
private struct DaemonRestartPopover: View {
    @Environment(AppModel.self) private var app
    @Environment(SceneModel.self) private var scene

    var body: some View {
        if let presentation = DaemonRestartPresentation.pending(app.local.store) {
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
        switch action {
        case .cancel:
            Button(action.title) { actions.perform(action) }
                .accessibilityIdentifier("daemon-restart-cancel")
        case .restartWhenIdle:
            Button(action.title) { actions.perform(action) }
                .help(action.help ?? "")
                .accessibilityIdentifier("daemon-restart-when-idle")
        case .stopNow:
            Button(action.title, role: .destructive) { actions.perform(action) }
                .help(action.help ?? "")
                .accessibilityIdentifier("daemon-restart-now")
        }
    }

    private func interrupt(_ agent: AgentID) async throws {
        guard let client = app.local.store.client else { throw ClientError.connectionClosed }
        try await client.interrupt(agent)
    }

    private var actions: DaemonRestartActions { DaemonRestartActions(store: app.local.store, scene: scene) }

    private func run(_ work: @escaping @MainActor () async throws -> Void) { actions.run(work) }
}
