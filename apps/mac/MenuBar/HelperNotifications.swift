import Foundation
import os
import PercolatorUI
@preconcurrency import UserNotifications

/// Posts the helper's notifications (low disk space #806, a busy simulator #1573) through the system centre: permission
/// asked at the first one (asking again is a no-op once answered), a later one for the subject replaces the delivered one
/// (`HelperNotice.identifier`), one is taken back once it no longer holds, a click opens Percolator, on the simulator in
/// the build queue when it is about one. Not under `PERCOLATOR_HOME` (a test daemon's helper never prompts).
@MainActor
final class HelperNotifications: NSObject, UNUserNotificationCenterDelegate {
    private static let logger = Logger(subsystem: "dev.percolator.menubar", category: "notifications")

    private let opener: AppOpener
    private let outbox = HelperNoticeOutbox(center: HelperNoticeOutbox.Center(
        authorize: { try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) },
        add: { notice in
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            try await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: notice.identifier, content: content, trigger: nil))
        },
        remove: { identifiers in
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
        },
        failed: { logger.error("Couldn't post a notification: \($0.localizedDescription, privacy: .public)") }))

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

    func post(_ notice: HelperNotice) {
        guard Self.isEnabled else { return }
        Task { await outbox.post(notice) }
    }

    /// The volume is above the threshold or the simulator calm again: the warning would be stale.
    func retract(_ identifiers: [String]) {
        guard Self.isEnabled else { return }
        outbox.retract(identifiers)
    }

    private static let episodesKey = "highCPUEpisodes"

    /// `MenuBarHelperModel.Effects.loadEpisodes`.
    static func loadEpisodes() -> [String: Date] {
        guard isEnabled else { return [:] }
        return UserDefaults.standard.dictionary(forKey: episodesKey) as? [String: Date] ?? [:]
    }

    static func saveEpisodes(_ episodes: [String: Date]) {
        guard isEnabled else { return }
        UserDefaults.standard.set(episodes, forKey: episodesKey)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let udid = SimulatorHighCPUPresentation.udid(ofIdentifier: response.notification.request.identifier)
        await MainActor.run { if let udid { opener.open(queueSimulator: udid) } else { opener.openApp() } }
    }
}
