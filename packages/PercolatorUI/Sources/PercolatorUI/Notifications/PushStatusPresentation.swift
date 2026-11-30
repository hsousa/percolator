import Foundation
import PercolatorClient
import PercolatorProtocol

/// The words for a notification kind group (#1128), the same on every client.
extension NotificationKindGroup {
    public func title(locale: Locale = .current) -> String {
        switch self {
        case .needsYou: String(localized: "Needs You", bundle: #bundle, locale: locale)
        case .finished: String(localized: "Finished and Reports", bundle: #bundle, locale: locale)
        case .limits: String(localized: "Usage Limits", bundle: #bundle, locale: locale)
        case .terminal: String(localized: "Terminal Alerts", bundle: #bundle, locale: locale)
        }
    }

    public func detail(locale: Locale = .current) -> String {
        switch self {
        case .needsYou: String(localized: "Approvals, questions and sites to allow.", bundle: #bundle, locale: locale)
        case .finished: String(localized: "A turn ended, or an agent reported done, blocked, failed or a hand-off.", bundle: #bundle, locale: locale)
        case .limits: String(localized: "A usage limit was reached or reset.", bundle: #bundle, locale: locale)
        case .terminal: String(localized: "A terminal rang its bell or asked for attention.", bundle: #bundle, locale: locale)
        }
    }
}

/// A push problem in Settings ▸ Notifications (#1128, next to `NotificationPermissionPresentation`): the APNs or relay
/// registration failed, or a host refused (on that host's row). Each state has a text and one action. Pure.
public struct PushStatusPresentation: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// iOS gave no device token (`didFailToRegisterForRemoteNotifications`), with its message.
        case apnsFailed(String)
        case relayFailed(PushRelayError)
        /// One host's answer to `push.register`.
        case host(PushHostState)
    }

    public enum Action: Equatable, Sendable {
        /// Ask iOS for a token again.
        case retryAPNs
        /// Register with the relay again.
        case retryRelay
        /// Send the host's registration again (reconnect).
        case retryHost
        /// Nothing to do here (fine, off, or waiting).
        case none
    }

    public let title: String
    public let detail: String?
    public let isProblem: Bool
    public let action: Action
    public let actionTitle: String?

    public init(_ state: State, locale: Locale = .current) {
        let retry = String(localized: "Try Again", bundle: #bundle, locale: locale)
        switch state {
        case .apnsFailed(let message):
            title = String(localized: "This iPhone couldn't register for notifications", bundle: #bundle, locale: locale)
            detail = message
            isProblem = true
            action = .retryAPNs
            actionTitle = retry
        case .relayFailed(let error):
            title = String(localized: "The notification relay didn't register this device", bundle: #bundle, locale: locale)
            detail = Self.describe(error, locale: locale)
            isProblem = true
            action = .retryRelay
            actionTitle = retry
        case .host(let host):
            switch host {
            case .off:
                title = String(localized: "Off", bundle: #bundle, locale: locale)
                detail = nil
                isProblem = false
                action = .none
                actionTitle = nil
            case .pending:
                title = String(localized: "Waiting for the host", bundle: #bundle, locale: locale)
                detail = nil
                isProblem = false
                action = .none
                actionTitle = nil
            case .registered:
                title = String(localized: "Notifications on", bundle: #bundle, locale: locale)
                detail = nil
                isProblem = false
                action = .none
                actionTitle = nil
            case .relayRefused(let message):
                title = String(localized: "This host refused the relay", bundle: #bundle, locale: locale)
                detail = message
                isProblem = true
                action = .retryHost
                actionTitle = retry
            case .failed(let message):
                title = String(localized: "This host didn't take the registration", bundle: #bundle, locale: locale)
                detail = message
                isProblem = true
                action = .retryHost
                actionTitle = retry
            }
        }
    }

    static func describe(_ error: PushRelayError, locale: Locale) -> String {
        switch error {
        case .unreachable(let message):
            String(localized: "Couldn't reach it: \(message)", bundle: #bundle, locale: locale)
        case .status(429):
            String(localized: "It's busy (too many requests). It tries again later.", bundle: #bundle, locale: locale)
        case .status(let code) where code >= 500:
            String(localized: "It's unavailable right now (HTTP \(code)). It tries again later.", bundle: #bundle, locale: locale)
        case .status(let code):
            String(localized: "It refused the registration (HTTP \(code)).", bundle: #bundle, locale: locale)
        case .malformedAnswer:
            String(localized: "Its answer wasn't understood.", bundle: #bundle, locale: locale)
        }
    }
}

/// The sessions-list banner while push is on but broken (#1128): notifications can't show (permission denied, banners
/// off) or a registration failed (APNs, the relay, a host). Nil = no banner. The action opens Settings ▸ Notifications.
public struct PushBannerPresentation: Equatable, Sendable {
    public let title: String
    public let detail: String

    public init?(
        enabled: Bool, permission: NotificationPermission?, apnsFailure: String?, relayFailure: PushRelayError?,
        hostStates: [PushHostState], locale: Locale = .current
    ) {
        guard enabled else { return nil }
        if permission == .denied || permission == .alertsOff {
            title = String(localized: "Notifications can't show", bundle: #bundle, locale: locale)
            detail = permission == .denied
                ? String(localized: "They're turned off for this app in Settings.", bundle: #bundle, locale: locale)
                : String(localized: "Banners are off for this app in Settings.", bundle: #bundle, locale: locale)
        } else if apnsFailure != nil || relayFailure != nil {
            title = String(localized: "Notifications aren't set up", bundle: #bundle, locale: locale)
            detail = String(localized: "This device's registration failed. Open Settings to try again.", bundle: #bundle, locale: locale)
        } else if hostStates.contains(where: \.isProblem) {
            title = String(localized: "A host won't send notifications", bundle: #bundle, locale: locale)
            detail = String(localized: "It refused this device's registration. Open Settings for details.", bundle: #bundle, locale: locale)
        } else {
            return nil
        }
    }
}
