import PercolatorClient
import PercolatorUI
import SwiftUI

/// Tells the person why the window may be stale or empty: the daemon is unreachable, being replaced, of another
/// version, stopped (the menu bar's Quit Daemon: Start Daemon starts it again) or needs approval
/// (`ConnectionBannerModel` decides what it says). Replace asks first: it stops the daemon's terminals and agents.
struct ConnectionBanner: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirming = false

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

    var body: some View {
        let model = self.model
        VStack(spacing: 0) {
            if let message = model.message {
                banner(message, model: model)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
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
            if action != .replace { confirming = false }
        }
        .reportsPresentation("replace-daemon-confirm", isPresented: confirming)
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
            switch model.action {
            case .replace?:
                Button("Replace") { confirming = true }
                    .help("Restart the daemon from this copy. Running terminals and agents stop.")
                    .accessibilityIdentifier("replace-daemon-button")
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
}
