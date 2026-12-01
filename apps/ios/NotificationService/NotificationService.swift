import Foundation
import PercolatorClient
import PercolatorProtocol
import UserNotifications

/// Opens a relay push (#1129, ADR 0033) and shows what the host sealed: its words, one thread per session, the
/// category whose actions it takes (#438), time-sensitive for needs-you, ids a tap routes by, and the badge (every
/// host's needs-you count). Rules live in Client `PushInbox`; this only reads storage and fills the system content.
///
/// Nothing visible = an empty `UNNotificationContent()` (no title, body, sound or badge): the drop the OS allows
/// without the filtering entitlement (`docs/internals/push.md` Phone side).
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(
        _ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        // Synchronous (keychain, App Group file and defaults): nothing is left for `serviceExtensionTimeWillExpire`.
        contentHandler(PushExtensionContent.content(for: request.content.userInfo, now: Date()))
    }
}

enum PushExtensionContent {
    static func content(for userInfo: [AnyHashable: Any], now: Date) -> UNNotificationContent {
        guard let flavor = try? AppFlavor.current(),
              let storage = try? HostStorage.appGroup(flavor.appGroup, keychainAccessGroup: flavor.keychainAccessGroup) else {
            return UNNotificationContent()
        }
        let defaults = UserDefaults(suiteName: flavor.appGroup)
        let inbox = PushInbox.load(storage: storage, defaults: defaults)
        guard let notice = inbox.alert(payload: PushInbox.payload(in: userInfo), now: now).notice else { return UNNotificationContent() }
        let counts = PushBadgeCounts(defaults: defaults)
        counts.record(notice.alert.needsYouCount, host: notice.host, sentAt: notice.alert.sentAt)
        return content(for: notice, badge: counts.total)
    }

    static func content(for notice: PushNotice, badge: Int) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        if let subtitle = notice.subtitle { content.subtitle = subtitle }
        content.body = notice.body
        content.threadIdentifier = notice.threadIdentifier
        content.categoryIdentifier = notice.categoryIdentifier ?? ""
        content.userInfo = notice.userInfo
        content.badge = NSNumber(value: badge)
        switch notice.level {
        case .timeSensitive:
            content.interruptionLevel = .timeSensitive
            content.sound = .default
        case .active:
            content.interruptionLevel = .active
            content.sound = .default
        case .passive:
            content.interruptionLevel = .passive
        }
        return content
    }
}
