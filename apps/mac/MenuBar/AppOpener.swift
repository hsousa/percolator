import AppKit
import os
import PercolatorClient
import PercolatorProtocol

/// Opens the app this helper is embedded in (never another copy), or one of its sessions through
/// `<scheme>://session?id=…` (`AppModel.openURL` routes it). Does nothing for a helper run outside an app bundle.
@MainActor
struct AppOpener {
    private static let logger = Logger(subsystem: "dev.percolator.menubar", category: "open")

    let appURL: URL? = ContainingApp.url(ofHelper: Bundle.main.bundleURL)

    func openApp() {
        guard let appURL else { return }
        Task {
            do {
                _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                Self.logger.error("Couldn't open the app: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func open(session: SessionID) {
        guard let appURL else { return }
        let url = AppURLRoute.sessionURL(session)
        Task {
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                Self.logger.error("Couldn't open a session in the app: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
