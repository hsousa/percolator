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
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusWaiting)
                }
                Text(message)
                Spacer()
                if app.local.store.mismatchPersists, app.launcher != nil {
                    Button("Replace") { Task { await app.replaceDaemon() } }
                        .help("Restart the daemon from this copy. Running terminals and agents stop.")
                        .accessibilityIdentifier("replace-daemon-button")
                } else if app.launchState == .requiresApproval {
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
        if app.local.store.mismatchPersists { return false }
        switch app.launchState {
        case .requiresApproval?, .failed?: return false
        case .enabled?, nil: return true
        }
    }

    /// Connected: nothing to say. Otherwise the registration problem (it explains the missing daemon), else the
    /// connection's. The initial `connecting` state says nothing, so the banner doesn't flash at launch.
    private var message: String? {
        if case .connected = app.local.store.connection { return nil }
        // The automatic replacement already ran once and the daemon still differs: the person decides.
        if app.local.store.mismatchPersists {
            if let detail = app.local.store.mismatchDetail {
                return String(localized: "Another copy of Percolator owns the daemon (\(detail)).")
            }
            return String(localized: "Another copy of Percolator owns the daemon.")
        }
        switch app.launchState {
        case .requiresApproval?: return String(localized: "Allow Percolator's background service in System Settings → Login Items.")
        case .failed(let reason)?: return String(localized: "Couldn't start the background service: \(reason)")
        case .enabled?, nil: break
        }
        switch app.local.store.connection {
        case .connected, .connecting: return nil
        case .reconnecting: return String(localized: "Reconnecting to the daemon…")
        case .versionMismatch: return String(localized: "Restarting the daemon: it is a different version.")
        // Only a remote host's store blocks (#158 words it); kept neutral for completeness.
        case .blocked: return String(localized: "Can't connect to the daemon.")
        }
    }
}
