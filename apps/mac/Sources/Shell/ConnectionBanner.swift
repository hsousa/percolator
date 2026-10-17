import PercolatorClient
import PercolatorUI
import SwiftUI

/// Tells the person why the window may be stale or empty: the daemon is unreachable, being replaced, or needs
/// approval.
struct ConnectionBanner: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let message {
            HStack(spacing: Spacing.m) {
                if showsSpinner {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Text(message)
                Spacer()
                if app.launchState == .requiresApproval {
                    Button("Open Settings") { app.launcher?.openLoginItemsSettings() }
                }
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            .background(.bar)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("connection-banner")
        }
    }

    /// A registration problem is a warning, not progress.
    private var showsSpinner: Bool {
        switch app.launchState {
        case .requiresApproval?, .failed?: false
        case .enabled?, nil: true
        }
    }

    /// Connected: nothing to say. Otherwise the registration problem (it explains the missing daemon), else the
    /// connection's. The initial `connecting` state says nothing, so the banner doesn't flash at launch.
    private var message: String? {
        if case .connected = app.store.connection { return nil }
        switch app.launchState {
        case .requiresApproval?: return "Allow Percolator's background service in System Settings → Login Items."
        case .failed(let reason)?: return "Couldn't start the background service: \(reason)"
        case .enabled?, nil: break
        }
        switch app.store.connection {
        case .connected, .connecting: return nil
        case .reconnecting: return "Reconnecting to the daemon…"
        case .versionMismatch: return "Restarting the daemon: it is a different version."
        }
    }
}
