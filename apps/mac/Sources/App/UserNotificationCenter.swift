import Foundation
import os
import PercolatorClient
import PercolatorProtocol
import UserNotifications

/// What a notification response asks for, read from its action id and userInfo. Pure, so it is tested without a centre.
enum NotificationAction: Equatable, Sendable {
    case open(NotificationClick)
    case respond(host: HostRef, session: SessionID, agent: AgentID, request: String, allow: Bool)

    static let approvalCategory = "approval"
    static let allowIdentifier = "approval.allow"
    static let denyIdentifier = "approval.deny"
    static let agentKey = "agent"
    static let requestKey = "request"

    /// nil for a dismissal, an unknown action id, or a response missing what it needs.
    init?(userInfo: [AnyHashable: Any], actionIdentifier: String) {
        switch actionIdentifier {
        case UNNotificationDefaultActionIdentifier:
            guard let click = NotificationClick(userInfo: userInfo) else { return nil }
            self = .open(click)
        case Self.allowIdentifier, Self.denyIdentifier:
            guard case .session(let target)? = NotificationClick(userInfo: userInfo),
                  let agent = (userInfo[Self.agentKey] as? String).flatMap(AgentID.init(string:)),
                  let request = userInfo[Self.requestKey] as? String, !request.isEmpty else { return nil }
            self = .respond(
                host: target.host, session: target.session, agent: agent, request: request,
                allow: actionIdentifier == Self.allowIdentifier)
        default:
            return nil
        }
    }
}

/// The real notification centre, shared by every host's controller. Clicking a notification asks the app to show its
/// host and session, or a pairing's prompt (`NotificationClick`).
final class UserNotificationCenter: NSObject, @unchecked Sendable {
    private let center = UNUserNotificationCenter.current()
    private let log = Logger(subsystem: "com.butitworks.percolator", category: "notifications")
    private let onOpen: @MainActor @Sendable (HostRef, SessionID) -> Void
    private let onOpenPairing: @MainActor @Sendable (String) -> Void
    private let onRespond: @MainActor @Sendable (HostRef, SessionID, AgentID, String, Bool) async -> Void

    init(
        onOpen: @escaping @MainActor @Sendable (HostRef, SessionID) -> Void,
        onOpenPairing: @escaping @MainActor @Sendable (String) -> Void,
        onRespond: @escaping @MainActor @Sendable (HostRef, SessionID, AgentID, String, Bool) async -> Void
    ) {
        self.onOpen = onOpen
        self.onOpenPairing = onOpenPairing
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
    /// Asks for permission (the system prompts once), then answers `allowsNotifications()`.
    func requestAuthorization() async -> Bool {
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            let status = await center.notificationSettings().authorizationStatus.rawValue
            log.notice("authorization granted=\(granted) status=\(status)")
        } catch {
            log.error("authorization failed: \(error)")
        }
        return await allowsNotifications()
    }

    /// False once the person turned Percolator's notifications off in System Settings (or declined the prompt); true
    /// while undecided too (the prompt may still be up).
    func allowsNotifications() async -> Bool {
        await center.notificationSettings().authorizationStatus != .denied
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
        case .open(.session(let target)): await onOpen(target.host, target.session)
        case .respond(let host, let session, let agent, let request, let allow):
            await onRespond(host, session, agent, request, allow)
        case nil: break
        }
    }
}

/// Used under UI tests and hosted unit tests: no permission prompts, nothing posted.
struct NullNotificationCenter: NotificationPosting {
    func post(_ content: NotificationContent) async {}
    func removeDelivered(host: HostRef, session: SessionID) async {}
    func removeDelivered(identifiers: [String]) {}
    func removeDeliveredTerminals(host: HostRef, session: SessionID) async {}
    func removeAllDelivered(host: HostRef) async {}
    func postPairing(_ content: PairingNotificationContent) async {}
    func removePairing(id: String) async {}
}
