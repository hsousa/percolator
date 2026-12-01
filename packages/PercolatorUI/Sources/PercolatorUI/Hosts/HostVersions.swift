import Foundation
import PercolatorClient
import PercolatorProtocol

/// Both sides' versions for a connected host's details (ADR 0036): the Mac and iOS apps release on their own, and a
/// host inside the protocol window may run another version than this app.
public enum HostVersions {
    /// "Studio: Percolator 26.3, protocol 163 · this Mac: 26.4 (12), protocol 164"; nil while the host isn't connected.
    public static func line(
        hostName: String, connection: DaemonStore.Connection, hostProtocol: Int?, app: AppVersion, appProtocol: Int = ProtocolVersion.current,
        device: String
    ) -> String? {
        guard case .connected(let daemonVersion) = connection, let hostProtocol else { return nil }
        return String(
            localized: "\(hostName): Percolator \(daemonVersion), protocol \(hostProtocol) · this \(device): \(app.display), protocol \(appProtocol)",
            bundle: #bundle
        )
    }

    /// What this build connects to: hosts speaking `minimumPeer` or newer that still accept `current`.
    public static func window(_ window: ProtocolWindow = ProtocolVersion.window) -> String {
        window.minimumPeer == window.current
            ? String(localized: "Connects to hosts at protocol \(window.current).", bundle: #bundle)
            : String(localized: "Connects to hosts at protocol \(window.minimumPeer) or newer that still accept \(window.current).", bundle: #bundle)
    }
}
