import Foundation
import os
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import UserNotifications

/// The real notification centre, shared by every host's controller. Clicking a notification asks the app to show its
/// host and session, a pairing's prompt, or a host with a pending person approval (`NotificationClick`).
final class UserNotificationCenter: NSObject, @unchecked Sendable {
    private let center = UNUserNotificationCenter.current()
    private let log = Logger(subsystem: "com.butitworks.percolator", category: "notifications")
    private let onOpen: @MainActor @Sendable (HostRef, SessionID) -> Void
    private let onOpenPairing: @MainActor @Sendable (String) -> Void
    private let onOpenPersonApproval: @MainActor @Sendable (HostRef) -> Void
    private let onRespond: @MainActor @Sendable (HostRef, SessionID, AgentID, String, Bool) async -> Void

    init(
        onOpen: @escaping @MainActor @Sendable (HostRef, SessionID) -> Void,
        onOpenPairing: @escaping @MainActor @Sendable (String) -> Void,
        onOpenPersonApproval: @escaping @MainActor @Sendable (HostRef) -> Void,
        onRespond: @escaping @MainActor @Sendable (HostRef, SessionID, AgentID, String, Bool) async -> Void
    ) {
        self.onOpen = onOpen
        self.onOpenPairing = onOpenPairing
        self.onOpenPersonApproval = onOpenPersonApproval
        self.onRespond = onRespond
        super.init()
        center.delegate = self
        // Allow / Deny answer in place: no foreground, nothing destructive (Deny declines one tool call).
        let category = UNNotificationCategory(
            identifier: NotificationAction.approvalCategory,
            actions: [
                UNNotificationAction(
                    identifier: NotificationAction.allowIdentifier, title: String(localized: "Allow"), options: []),
                UNNotificationAction(
                    identifier: NotificationAction.denyIdentifier, title: String(localized: "Deny"), options: []),
            ],
            intentIdentifiers: [], options: []
        )
        center.setNotificationCategories([category])
    }
}

extension UserNotificationCenter {
    /// Asks for permission (the system prompts once), then answers `permission()`.
    func requestAuthorization() async -> NotificationPermission {
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            let status = await center.notificationSettings().authorizationStatus.rawValue
            log.notice("authorization granted=\(granted) status=\(status)")
        } catch {
            log.error("authorization failed: \(error)")
        }
        return await permission()
    }

    /// The system's current state for Percolator (System Settings ▸ Notifications).
    func permission() async -> NotificationPermission {
        let settings = await center.notificationSettings()
        return NotificationPermission(status: settings.authorizationStatus, alertStyle: settings.alertStyle)
    }
}

extension UserNotificationCenter: NotificationPosting {

    func post(_ content: NotificationContent) async {
        let body = UNMutableNotificationContent()
        body.title = content.title
        body.body = content.body
        body.subtitle = content.subtitle
        body.userInfo = content.userInfo
        if let category = content.categoryIdentifier { body.categoryIdentifier = category }
        // Host-qualified: a newer notification for the same session on the same host replaces the delivered one. One
        // This Mac delivered under the pre-upgrade bare id is removed, so it is replaced too rather than shown twice.
        let identifier = content.identifier
        // A slot or terminal notice lives beside the turn notification: it replaces only an earlier one of its own.
        let stale = content.staleIdentifiers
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
            withIdentifiers: NotificationContent.readIdentifiers(host: host, session: session)
        )
    }

    func removeDelivered(identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    func removeDeliveredTerminals(host: HostRef, session: SessionID) async {
        let rest = await center.deliveredNotifications().map(\.request.identifier)
            .filter { NotificationContent.isTerminal($0, host: host, session: session) }
        removeDelivered(identifiers: rest)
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

    func postPersonApproval(_ content: PersonApprovalNotificationContent) async {
        let body = UNMutableNotificationContent()
        body.title = content.title
        body.subtitle = content.subtitle
        body.body = content.body
        body.userInfo = content.userInfo
        do {
            try await center.add(UNNotificationRequest(identifier: content.identifier, content: body, trigger: nil))
            log.notice("posted \(content.identifier)")
        } catch {
            log.error("person approval post failed: \(error)")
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
        let info = response.notification.request.content.userInfo
        switch NotificationAction(userInfo: info, actionIdentifier: response.actionIdentifier) {
        case .open(.pairing(let id)): await onOpenPairing(id)
        case .open(.personApproval(let host)): await onOpenPersonApproval(host)
        case .open(.session(let target)): await onOpen(target.host, target.session)
        case .respond(let host, let session, let agent, let request, let allow):
            await onRespond(host, session, agent, request, allow)
        case nil: break
        }
    }
}
