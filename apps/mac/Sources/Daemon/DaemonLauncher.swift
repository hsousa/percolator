import Foundation
import ServiceManagement

/// What `DaemonLauncher` needs from `SMAppService`, so registration logic is tested without launchd.
@MainActor
protocol ServiceRegistration {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() async throws
}

extension SMAppService: @MainActor ServiceRegistration {}

/// Registers this build's embedded `percolatord` as a LaunchAgent (Debug and Release have distinct labels and plists).
@MainActor
final class DaemonLauncher {
    enum State: Equatable {
        case enabled
        /// The person has to allow Percolator's background service in System Settings → Login Items.
        case requiresApproval
        case failed(String)
    }

    private let service: any ServiceRegistration

    init(service: any ServiceRegistration = SMAppService.agent(plistName: DaemonIdentity.plistName)) {
        self.service = service
    }

    /// Registers the agent unless it already is; reports where that leaves it.
    func ensureRegistered() -> State {
        switch service.status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered, .notFound:
            do { try service.register() } catch { return .failed(error.localizedDescription) }
            return state()
        @unknown default:
            return .failed("Unknown service status")
        }
    }

    /// Replaces a daemon of the wrong version: unregistering stops it, registering starts the bundled one.
    /// Unregistering stops the daemon's live terminals and agents without warning; only the version-mismatch path
    /// calls this.
    func restart() async {
        try? await service.unregister()
        try? service.register()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private func state() -> State {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        default: .failed("The background service is not registered")
        }
    }
}
