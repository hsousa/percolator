import Foundation
import UserNotifications

/// Whether the system lets this app show notifications (#105): the system's notification settings read as one state,
/// shown in Settings ▸ Notifications on both apps (`NotificationPermissionPresentation`).
public enum NotificationPermission: String, Sendable, CaseIterable {
    /// Never asked (the prompt may still be up).
    case notDetermined
    /// The person declined the prompt or turned them off in Settings.
    case denied
    /// Delivered quietly to Notification Center, no banner or sound.
    case provisional
    case allowed
    /// Allowed, but the alert style is None: they land in Notification Center unseen.
    case alertsOff

    /// `UNNotificationSettings.authorizationStatus` + `.alertStyle`; ephemeral (App Clips) counts as allowed.
    public init(status: UNAuthorizationStatus, alertStyle: UNAlertStyle) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .denied: self = .denied
        case .provisional: self = .provisional
        default: self = alertStyle == .none ? .alertsOff : .allowed
        }
    }

    /// Whether hosts should send notification events: every state but a denial (undecided may still say yes; a quiet
    /// delivery still lands in Notification Center).
    public var allowsPosting: Bool { self != .denied }
}

/// What Settings ▸ Notifications shows for a `NotificationPermission`: a title, why it matters or what to turn on,
/// and the one action (ask, or open the system's settings). Pure; `locale` only for tests.
public struct NotificationPermissionPresentation: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// Show the system prompt (`requestAuthorization`).
        case requestPermission
        /// Open this app's page in the system's notification settings.
        case openSystemSettings
    }

    /// The platform's settings app, as its copy names it.
    public enum SettingsApp: Sendable {
        /// macOS: System Settings.
        case systemSettings
        /// iOS: Settings.
        case settings

        #if os(macOS)
        public static let current = SettingsApp.systemSettings
        #else
        public static let current = SettingsApp.settings
        #endif
    }

    public let title: String
    public let detail: String
    public let symbol: String
    /// Every state but `.allowed`: notifications won't reach the person as they arrive.
    public let isProblem: Bool
    public let action: Action
    public let actionTitle: String

    public init(
        _ permission: NotificationPermission, appName: String, settingsApp: SettingsApp = .current,
        locale: Locale = .current
    ) {
        let settings = switch settingsApp {
        case .systemSettings: String(localized: "System Settings", bundle: #bundle, locale: locale)
        case .settings: String(localized: "Settings", bundle: #bundle, locale: locale)
        }
        let open = String(localized: "Open \(settings)", bundle: #bundle, locale: locale)
        switch permission {
        case .notDetermined:
            title = String(localized: "Notifications aren't set up", bundle: #bundle, locale: locale)
            detail = String(
                localized: "Allow \(appName) to notify you when an agent finishes or needs you.",
                bundle: #bundle, locale: locale)
            symbol = "bell"
            action = .requestPermission
            actionTitle = String(localized: "Allow Notifications", bundle: #bundle, locale: locale)
        case .denied:
            title = String(localized: "Notifications are off", bundle: #bundle, locale: locale)
            detail = String(
                localized: """
                    \(appName) can't tell you when an agent finishes or needs you: its notifications are turned off \
                    in \(settings).
                    """,
                bundle: #bundle, locale: locale)
            symbol = "bell.slash.fill"
            action = .openSystemSettings
            actionTitle = open
        case .provisional:
            title = String(localized: "Notifications arrive quietly", bundle: #bundle, locale: locale)
            detail = String(
                localized: """
                    They go to Notification Center without a banner or sound. Turn on banners in \(settings) to see \
                    them as they arrive.
                    """,
                bundle: #bundle, locale: locale)
            symbol = "bell.badge"
            action = .openSystemSettings
            actionTitle = open
        case .allowed:
            title = String(localized: "Notifications are on", bundle: #bundle, locale: locale)
            detail = String(
                localized: "\(appName) notifies you when an agent finishes or needs you.",
                bundle: #bundle, locale: locale)
            symbol = "bell.fill"
            action = .openSystemSettings
            actionTitle = open
        case .alertsOff:
            title = String(localized: "Banners are off", bundle: #bundle, locale: locale)
            detail = String(
                localized: """
                    Notifications go to Notification Center without showing. Turn on banners in \(settings) to see \
                    them as they arrive.
                    """,
                bundle: #bundle, locale: locale)
            symbol = "bell.badge"
            action = .openSystemSettings
            actionTitle = open
        }
        isProblem = permission != .allowed
    }
}
