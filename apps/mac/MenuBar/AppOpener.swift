import AppKit
import os
import PercolatorClient
import PercolatorProtocol

/// Opens the app this helper is embedded in (never another copy), one of its sessions through
/// `<scheme>://session?id=…` or a job window through `<scheme>://slot-job?id=…` (`AppModel.openURL` routes both). Does nothing for a helper run outside an app bundle.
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
        open(AppURLRoute.sessionURL(session))
    }

    /// `session`, showing its simulator tab on `udid` (which must exist already).
    func open(session: SessionID, simulator udid: String) {
        open(AppURLRoute.simulatorURL(session, udid: udid))
    }

    /// This Mac's job window (`<scheme>://slot-job?id=<pool:seq>`, #707).
    func open(slotJob: String) {
        open(AppURLRoute.slotJobURL(slotJob, scheme: AppURLRoute.scheme))
    }

    /// A booted simulator in the app's build queue (#1573).
    func open(queueSimulator udid: String) {
        open(AppURLRoute.queueSimulatorURL(udid))
    }

    private func open(_ url: URL) {
        guard let appURL else { return }
        Task {
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                Self.logger.error("Couldn't open a link in the app: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
