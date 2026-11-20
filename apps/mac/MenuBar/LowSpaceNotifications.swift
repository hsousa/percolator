import Foundation
import os
import PercolatorUI
@preconcurrency import UserNotifications

/// Posts the helper's low-space notifications (#806) through the system centre: permission asked at the first one
/// (asking again is a no-op once answered; the helper posts nothing else), a later one for the volume replaces the
/// delivered one (`Notice.identifier`), one is taken back once its volume leaves the live list, a click opens
/// Percolator. Not under `PERCOLATOR_HOME` (a test daemon's helper never prompts).
@MainActor
final class LowSpaceNotifications: NSObject, UNUserNotificationCenterDelegate {
    private static let logger = Logger(subsystem: "dev.percolator.menubar", category: "notifications")

    private let opener: AppOpener

    init(opener: AppOpener) {
        self.opener = opener
        super.init()
    }

    static var isEnabled: Bool { (ProcessInfo.processInfo.environment["PERCOLATOR_HOME"] ?? "").isEmpty }

    /// At launch: a click on a notification an earlier helper process posted reaches this one.
    func activate() {
        guard Self.isEnabled else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func post(_ notice: LowSpacePresentation.Notice) {
        guard Self.isEnabled else { return }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        let request = UNNotificationRequest(identifier: notice.identifier, content: content, trigger: nil)
        Task {
            do {
                guard try await center.requestAuthorization(options: [.alert, .sound]) else { return }
                try await center.add(request)
            } catch {
                Self.logger.error("Couldn't post a low-space notification: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// A volume above the threshold again: its warning would be stale.
    func retract(_ identifiers: [String]) {
        guard Self.isEnabled else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { opener.openApp() }
    }
}
