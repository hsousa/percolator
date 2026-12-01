import Foundation
import UserNotifications

/// The notification categories and actions every Percolator client registers (#438), shared by the Mac, the iOS app's
/// connected notifications and pushed ones (#1129/#1130): ids never change (delivered notifications keep theirs).
/// Allow, Allow Once and Reply need the device unlocked; Deny doesn't (it only declines). Nothing opens the app.
public enum NotificationCategories {
    public static var all: [UNNotificationCategory] {
        let allow = UNNotificationAction(
            identifier: NotificationAction.allowIdentifier, title: String(localized: "Allow", bundle: #bundle),
            options: [.authenticationRequired])
        let deny = UNNotificationAction(
            identifier: NotificationAction.denyIdentifier, title: String(localized: "Deny", bundle: #bundle), options: [])
        let reply = UNTextInputNotificationAction(
            identifier: NotificationAction.replyIdentifier, title: String(localized: "Reply", bundle: #bundle),
            options: [.authenticationRequired], textInputButtonTitle: String(localized: "Send", bundle: #bundle),
            textInputPlaceholder: String(localized: "Message to the agent", bundle: #bundle))
        let allowOnce = UNNotificationAction(
            identifier: NotificationAction.personAllowIdentifier, title: String(localized: "Allow Once", bundle: #bundle),
            options: [.authenticationRequired])
        let personDeny = UNNotificationAction(
            identifier: NotificationAction.personDenyIdentifier, title: String(localized: "Deny", bundle: #bundle),
            options: [.destructive])
        return [
            UNNotificationCategory(
                identifier: NotificationAction.approvalCategory, actions: [allow, deny, reply], intentIdentifiers: [], options: []),
            UNNotificationCategory(
                identifier: NotificationAction.questionCategory, actions: [reply], intentIdentifiers: [], options: []),
            UNNotificationCategory(
                identifier: NotificationAction.personCategory, actions: [allowOnce, personDeny], intentIdentifiers: [], options: []),
        ]
    }
}
