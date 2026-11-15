import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Tells the person why the window may be stale or empty: the daemon is unreachable, being replaced, of another
/// version, stopped (the menu bar's Quit Daemon: Start Daemon starts it again) or needs approval
/// (`ConnectionBannerModel` decides what it says). Replace asks first: it stops the daemon's terminals and agents.
struct ConnectionBanner: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirming = false
    /// A refused Restart Now / Cancel Restart of a drain (#494).
    @State private var drainError: String?

    private var model: ConnectionBannerModel {
        let store = app.local.store
        return ConnectionBannerModel(
            connection: store.connection, mismatch: store.mismatch, awaitingReplace: store.awaitingReplace,
            mismatchPersists: store.mismatchPersists, isReplacing: app.isReplacing,
            isStartingDaemon: app.isStartingDaemon, startFailed: app.startDaemonFailed, launchState: app.launchState,
            canReplace: app.replacer != nil,
            app: AppVersion.main()
        )
    }

    /// The connected daemon waits for idle agents before it restarts or quits (#494).
    private var connectedDrain: DaemonDrain? {
        guard case .connected = app.local.store.connection else { return nil }
        return app.local.store.drain
    }

    /// This Mac's daemon doesn't know this app as the person (#561, `Welcome.unverified`); remote hosts never say so.
    private var unverified: Bool {
        guard case .connected = app.local.store.connection else { return false }
        return app.local.store.isUnverified
    }

    var body: some View {
        let model = self.model
        let drain = connectedDrain
        let unverified = self.unverified
        VStack(spacing: 0) {
            if let message = model.message {
                banner(message, model: model)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let drain {
                drainBanner(drain)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if unverified {
                unverifiedBanner
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: drain)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: unverified)
        // The whole model: the banner appearing, and what changes inside it (spinner, Replace, Open Settings,
        // Start Daemon).
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model)
        .alert("Replace the daemon?", isPresented: $confirming) {
            Button("Replace", role: .destructive) { Task { await app.replaceDaemon() } }
                .accessibilityIdentifier("replace-daemon-confirm-replace")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("replace-daemon-confirm-cancel")
        } message: {
            Text(model.confirmationMessage ?? "")
                .accessibilityIdentifier("replace-daemon-confirm")
        }
        // The daemon connected (replaced elsewhere) or a registration problem took over: nothing left to confirm.
        .onChange(of: model.action) { _, action in
            if action != .replace, action != .restartNow { confirming = false }
        }
        .reportsPresentation("replace-daemon-confirm", isPresented: confirming)
        .alert("The daemon didn't answer.", isPresented: Binding(get: { drainError != nil }, set: { if !$0 { drainError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(drainError ?? "")
        }
    }

    private func banner(_ message: String, model: ConnectionBannerModel) -> some View {
        HStack(spacing: Spacing.m) {
            if model.showsSpinner {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusWaiting)
            }
            Text(message)
            Spacer()
            if model.offersRestartWhenIdle {
                Button("Restart When Idle") { Task { await app.local.store.requestRestartWhenIdle() } }
                    .help("Restart the daemon from this copy once its agents are idle. Running terminals restart.")
                    .accessibilityIdentifier("restart-when-idle-button")
            }
            switch model.action {
            case .replace?:
                Button("Replace") { confirming = true }
                    .help("Restart the daemon from this copy. Running terminals and agents stop.")
                    .accessibilityIdentifier("replace-daemon-button")
            case .restartNow?:
                Button("Restart Now") { confirming = true }
                    .help("Restart the daemon from this copy without waiting. Agents continue their turns after it.")
                    .accessibilityIdentifier("replace-daemon-now-button")
            case .openSettings?:
                Button("Open Settings") { app.launcher?.openLoginItemsSettings() }
            case .startDaemon?:
                Button("Start Daemon") { Task { await app.startDaemon() } }
                    .help("Start This Mac's daemon again.")
                    .accessibilityIdentifier("start-daemon-button")
            case nil:
                EmptyView()
            }
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("connection-banner")
    }

    /// Verify Again reconnects: the connector asks the rendezvous for a fresh person ticket.
    private var unverifiedBanner: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusWaiting)
            Text(verbatim: PersonVerification.banner)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("person-unverified-message")
            Spacer()
            Button("Verify Again") { Task { await app.local.store.restart() } }
                .help("Reconnect to the daemon and ask it again to verify this app as you.")
                .accessibilityIdentifier("person-unverified-verify-again")
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("person-unverified-banner")
    }

    private func drainBanner(_ drain: DaemonDrain) -> some View {
        let store = app.local.store
        // Only the blocking sessions (#636): another session's update never re-runs the banner.
        let blocking = Dictionary(
            drain.blockers.compactMap { store.session($0.sessionID) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return DaemonDrainBanner(
            drain: drain, sessions: blocking,
            onStopNow: { Task { await stopNow(drain) } },
            onCancel: { Task { await cancelDrain() } }
        )
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
        .background(.bar)
    }

    private func stopNow(_ drain: DaemonDrain) async {
        do {
            try await app.local.store.shutdownDaemon(restart: drain.action == .restart)
        } catch {
            drainError = ErrorMessage.text(for: error)
        }
    }

    private func cancelDrain() async {
        do {
            try await app.local.store.cancelDrain()
        } catch {
            drainError = ErrorMessage.text(for: error)
        }
    }
}
