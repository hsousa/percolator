import Foundation
import os
import PercolatorProtocol
import UserNotifications

/// The real notification centre. Clicking a notification asks the app to show its session.
final class UserNotificationCenter: NSObject, @unchecked Sendable {
    private let center = UNUserNotificationCenter.current()
    private let log = Logger(subsystem: "com.butitworks.percolator", category: "notifications")
    private let onOpen: @MainActor @Sendable (SessionID) -> Void

    init(onOpen: @escaping @MainActor @Sendable (SessionID) -> Void) {
        self.onOpen = onOpen
        super.init()
        center.delegate = self
    }

}

extension UserNotificationCenter: NotificationPosting {
    func requestAuthorization() async {
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            let status = await center.notificationSettings().authorizationStatus.rawValue
            log.notice("authorization granted=\(granted) status=\(status)")
        } catch {
            log.error("authorization failed: \(error)")
        }
    }

    func post(_ content: NotificationContent) async {
        let body = UNMutableNotificationContent()
        body.title = content.title
        body.body = content.body
        body.userInfo = ["session": content.sessionID.description]
        // The session id as the identifier: a newer notification for the same session replaces the delivered one.
        let identifier = content.sessionID.description
        do {
            try await center.add(UNNotificationRequest(identifier: identifier, content: body, trigger: nil))
            log.notice("posted \(identifier)")
        } catch {
            log.error("post failed: \(error)")
        }
    }

    func removeDelivered(for session: SessionID) async {
        center.removeDeliveredNotifications(withIdentifiers: [session.description])
    }

}

extension UserNotificationCenter: UNUserNotificationCenterDelegate {
    /// The policy already decided this one is worth showing, even with the app in front.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let raw = info["session"] as? String, let id = SessionID(string: raw) else { return }
        await onOpen(id)
    }
}

/// Used under UI tests and hosted unit tests: no permission prompts, nothing posted.
struct NullNotificationCenter: NotificationPosting {
    func requestAuthorization() async {}
    func post(_ content: NotificationContent) async {}
    func removeDelivered(for session: SessionID) async {}
}
