import Foundation
import os
import PercolatorClient
import PercolatorProtocol
import UserNotifications

/// The real notification centre, shared by every host's controller. Clicking a notification asks the app to show its
/// host and session, or a pairing's prompt (`NotificationClick`).
final class UserNotificationCenter: NSObject, @unchecked Sendable {
    private let center = UNUserNotificationCenter.current()
    private let log = Logger(subsystem: "com.butitworks.percolator", category: "notifications")
    private let onOpen: @MainActor @Sendable (HostRef, SessionID) -> Void
    private let onOpenPairing: @MainActor @Sendable (String) -> Void

    init(
        onOpen: @escaping @MainActor @Sendable (HostRef, SessionID) -> Void,
        onOpenPairing: @escaping @MainActor @Sendable (String) -> Void
    ) {
        self.onOpen = onOpen
        self.onOpenPairing = onOpenPairing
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
        body.userInfo = content.userInfo
        // Host-qualified: a newer notification for the same session on the same host replaces the delivered one. One
        // This Mac delivered under the pre-upgrade bare id is removed, so it is replaced too rather than shown twice.
        let identifier = content.identifier
        let stale = NotificationContent.deliveredIdentifiers(host: content.host, session: content.sessionID)
            .filter { $0 != identifier }
        if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
        do {
            try await center.add(UNNotificationRequest(identifier: identifier, content: body, trigger: nil))
            log.notice("posted \(identifier)")
        } catch {
            log.error("post failed: \(error)")
        }
    }

    func removeDelivered(host: HostRef, session: SessionID) async {
        center.removeDeliveredNotifications(
            withIdentifiers: NotificationContent.deliveredIdentifiers(host: host, session: session)
        )
    }

    func removeAllDelivered(host: HostRef) async {
        let identifiers = await center.deliveredNotifications().map(\.request.identifier)
            .filter { NotificationContent.isIdentifier($0, of: host) }
        guard !identifiers.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    func postPairing(_ content: PairingNotificationContent) async {
        let body = UNMutableNotificationContent()
        body.title = content.title
        body.body = content.body
        body.userInfo = content.userInfo
        do {
            try await center.add(UNNotificationRequest(identifier: content.identifier, content: body, trigger: nil))
            log.notice("posted \(content.identifier)")
        } catch {
            log.error("pairing post failed: \(error)")
        }
    }

    func removePairing(id: String) async {
        let identifier = PairingNotificationContent.identifier(for: id)
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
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
        switch NotificationClick(userInfo: response.notification.request.content.userInfo) {
        case .pairing(let id): await onOpenPairing(id)
        case .session(let target): await onOpen(target.host, target.session)
        case nil: break
        }
    }
}

/// Used under UI tests and hosted unit tests: no permission prompts, nothing posted.
struct NullNotificationCenter: NotificationPosting {
    func requestAuthorization() async {}
    func post(_ content: NotificationContent) async {}
    func removeDelivered(host: HostRef, session: SessionID) async {}
    func removeAllDelivered(host: HostRef) async {}
    func postPairing(_ content: PairingNotificationContent) async {}
    func removePairing(id: String) async {}
}
