import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct PushStatusPresentationTests {
    static let en = Locale(identifier: "en")

    @Test func everyStateMapsToItsTextAndAction() {
        typealias P = PushStatusPresentation
        let cases: [(P.State, String, String?, P.Action, Bool)] = [
            (.apnsFailed("no aps-environment"), "This iPhone couldn't register for notifications", "no aps-environment", .retryAPNs, true),
            (.relayFailed(.status(503)), "The notification relay didn't register this device",
             "It's unavailable right now (HTTP 503). It tries again later.", .retryRelay, true),
            (.relayFailed(.status(429)), "The notification relay didn't register this device",
             "It's busy (too many requests). It tries again later.", .retryRelay, true),
            (.relayFailed(.status(400)), "The notification relay didn't register this device",
             "It refused the registration (HTTP 400).", .retryRelay, true),
            (.relayFailed(.unreachable("offline")), "The notification relay didn't register this device",
             "Couldn't reach it: offline", .retryRelay, true),
            (.relayFailed(.malformedAnswer), "The notification relay didn't register this device",
             "Its answer wasn't understood.", .retryRelay, true),
            (.host(.off), "Off", nil, .none, false),
            (.host(.pending), "Waiting for the host", nil, .none, false),
            (.host(.registered), "Notifications on", nil, .none, false),
            (.host(.relayRefused("Add it to push.relays")), "This host refused the relay", "Add it to push.relays", .retryHost, true),
            (.host(.failed("bad key")), "This host didn't take the registration", "bad key", .retryHost, true),
        ]
        for (state, title, detail, action, problem) in cases {
            let shown = P(state, locale: Self.en)
            #expect(shown.title == title, "\(state)")
            #expect(shown.detail == detail, "\(state)")
            #expect(shown.action == action, "\(state)")
            #expect(shown.isProblem == problem, "\(state)")
            #expect((shown.actionTitle != nil) == (action != .none), "\(state)")
        }
    }

    @Test func everyGroupHasWords() {
        for group in NotificationKindGroup.allCases {
            #expect(!group.title(locale: Self.en).isEmpty)
            #expect(!group.detail(locale: Self.en).isEmpty)
        }
        #expect(NotificationKindGroup.needsYou.title(locale: Self.en) == "Needs You")
    }

    @Test func theBannerShowsOnlyWhilePushIsOnButBroken() {
        func banner(
            enabled: Bool = true, permission: NotificationPermission? = .allowed, apns: String? = nil, relay: PushRelayError? = nil,
            hosts: [PushHostState] = [.registered]
        ) -> PushBannerPresentation? {
            PushBannerPresentation(
                enabled: enabled, permission: permission, apnsFailure: apns, relayFailure: relay, hostStates: hosts, locale: Self.en)
        }
        #expect(banner() == nil)
        #expect(banner(permission: nil) == nil)
        #expect(banner(permission: .notDetermined) == nil)
        #expect(banner(permission: .provisional) == nil)
        #expect(banner(hosts: [.pending, .off]) == nil)
        #expect(banner(enabled: false, permission: .denied, apns: "x", hosts: [.failed("x")]) == nil)
        #expect(banner(permission: .denied)?.title == "Notifications can't show")
        #expect(banner(permission: .denied)?.detail == "They're turned off for this app in Settings.")
        #expect(banner(permission: .alertsOff)?.detail == "Banners are off for this app in Settings.")
        #expect(banner(apns: "x")?.title == "Notifications aren't set up")
        #expect(banner(relay: .status(503))?.title == "Notifications aren't set up")
        #expect(banner(hosts: [.registered, .relayRefused("x")])?.title == "A host won't send notifications")
        // The permission problem wins: it's the one the person must fix first.
        #expect(banner(permission: .denied, relay: .status(503))?.title == "Notifications can't show")
    }
}
