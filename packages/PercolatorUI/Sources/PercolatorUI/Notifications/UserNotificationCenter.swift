import Foundation
import os
import PercolatorClient
import PercolatorProtocol
import Synchronization
import UserNotifications

/// The system's notification centre for both apps (#438): posts and removes what `NotificationController`,
/// `PairingNotifier` and `PersonApprovalNotifier` ask for, registers the shared categories (`NotificationCategories`)
/// and hands every response to `onResponse` as a `NotificationAction`. Made at launch, before any window: a response
/// that launched the app arrives right after and is lost without a delegate. Untestable in packages (needs an app
/// bundle): the rules it applies live in `NotificationContent`/`NotificationAction`.
public final class UserNotificationCenter: NSObject, @unchecked Sendable {
    private let center = UNUserNotificationCenter.current()
    private let log = Logger(subsystem: "dev.percolator.ui", category: "notifications")
    private let onResponse: @MainActor @Sendable (NotificationAction) async -> Void
    /// Whether a person approval carries Allow Once / Deny (iOS); the Mac answers only in its armed sheet.
    private let answersPersonApprovals: Bool
    /// The app lock (#432) is on: every action opens the app and only shows what it is about (#1130).
    private let opensApp = Mutex(false)

    public init(answersPersonApprovals: Bool, onResponse: @escaping @MainActor @Sendable (NotificationAction) async -> Void) {
        self.onResponse = onResponse
        self.answersPersonApprovals = answersPersonApprovals
        super.init()
        center.delegate = self
        center.setNotificationCategories(Set(NotificationCategories.all))
    }

    /// The app lock (#432) turned on or off: re-registers the categories (on: every action opens the app) and, while on,
    /// hands every action back as a tap (`NotificationAction.opening`), so nothing is answered before an unlock.
    public func setOpensApp(_ on: Bool) {
        opensApp.withLock { $0 = on }
        center.setNotificationCategories(Set(NotificationCategories.all(opensApp: on)))
    }

    /// Asks for permission (the system prompts once), then answers `permission()`.
    public func requestAuthorization() async -> NotificationPermission {
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            let status = await center.notificationSettings().authorizationStatus.rawValue
            log.notice("authorization granted=\(granted) status=\(status)")
        } catch {
            log.error("authorization failed: \(error)")
        }
        return await permission()
    }

    /// The system's current state for Percolator (Settings ▸ Notifications).
    public func permission() async -> NotificationPermission {
        let settings = await center.notificationSettings()
        return NotificationPermission(status: settings.authorizationStatus, alertStyle: settings.alertStyle)
    }

    private func add(identifier: String, _ body: UNMutableNotificationContent) async {
        do {
            try await center.add(UNNotificationRequest(identifier: identifier, content: body, trigger: nil))
            log.notice("posted \(identifier)")
        } catch {
            log.error("post failed: \(error)")
        }
    }
}

extension UserNotificationCenter: NotificationPosting {
    public func post(_ content: NotificationContent) async {
        let body = UNMutableNotificationContent()
        body.title = content.title
        body.body = content.body
        body.subtitle = content.subtitle
        body.userInfo = content.userInfo
        body.threadIdentifier = content.sessionID.description  // as pushed ones (#1129): one thread per session
        if let category = content.categoryIdentifier { body.categoryIdentifier = category }
        // A turn notification replaces its agent's earlier one and its session's earlier forms (This Mac's bare pre-upgrade id included); a slot or
        // terminal notice only an earlier one of its own (same identifier).
        let stale = content.staleIdentifiers
        if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
        await add(identifier: content.identifier, body)
    }

    public func removeDelivered(host: HostRef, session: SessionID, agent: AgentID?) async {
        center.removeDeliveredNotifications(withIdentifiers: NotificationContent.readIdentifiers(host: host, session: session, agent: agent))
    }

    public func removeDelivered(identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    public func removeAllDelivered(host: HostRef, session: SessionID) async {
        let rest = await center.deliveredNotifications().map(\.request.identifier)
            .filter { NotificationContent.isIdentifier($0, of: session, on: host) }
        removeDelivered(identifiers: rest)
    }

    public func removeAllDelivered(host: HostRef) async {
        let identifiers = await center.deliveredNotifications().map(\.request.identifier)
            .filter { NotificationContent.isIdentifier($0, of: host) }
        removeDelivered(identifiers: identifiers)
    }

    public func postPairing(_ content: PairingNotificationContent) async {
        let body = UNMutableNotificationContent()
        body.title = content.title
        body.body = content.body
        body.userInfo = content.userInfo
        await add(identifier: content.identifier, body)
    }

    public func postPersonApproval(_ content: PersonApprovalNotificationContent) async {
        let body = UNMutableNotificationContent()
        body.title = content.title
        body.subtitle = content.subtitle
        body.body = content.body
        body.userInfo = content.userInfo
        if answersPersonApprovals { body.categoryIdentifier = content.categoryIdentifier }
        await add(identifier: content.identifier, body)
    }

    public func removePairing(id: String) async {
        let identifier = PairingNotificationContent.identifier(for: id)
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    public func delivered() async -> [DeliveredNotification] {
        await center.deliveredNotifications().map { note in
            var info: [String: String] = [:]
            for (key, value) in note.request.content.userInfo {
                if let key = key as? String, let value = value as? String { info[key] = value }
            }
            return DeliveredNotification(identifier: note.request.identifier, userInfo: info, date: note.date)
        }
    }
}

extension UserNotificationCenter: UNUserNotificationCenterDelegate {
    /// The policy already decided this one is worth showing, even with the app in front.
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    public func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let text = (response as? UNTextInputNotificationResponse)?.userText
        guard let action = NotificationAction(userInfo: info, actionIdentifier: response.actionIdentifier, text: text) else { return }
        await onResponse(opensApp.withLock { $0 } ? action.opening : action)
    }
}
