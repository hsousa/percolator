import Foundation
import Testing
import UserNotifications
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct NotificationPermissionTests {
    @Test func theSystemSettingsReadAsOneState() {
        #expect(NotificationPermission(status: .notDetermined, alertStyle: .none) == .notDetermined)
        #expect(NotificationPermission(status: .denied, alertStyle: .banner) == .denied)
        #expect(NotificationPermission(status: .provisional, alertStyle: .none) == .provisional)
        #expect(NotificationPermission(status: .authorized, alertStyle: .banner) == .allowed)
        #expect(NotificationPermission(status: .authorized, alertStyle: .alert) == .allowed)
        #expect(NotificationPermission(status: .authorized, alertStyle: .none) == .alertsOff, "allowed, banners off")
    }

    /// Hosts send notification events unless the person said no: undecided too (the prompt may still be up), and a
    /// quiet delivery still lands in Notification Center.
    @Test func onlyADenialStopsPosting() {
        #expect(NotificationPermission.allCases.filter { !$0.allowsPosting } == [.denied])
    }

    @Test func everyStateMapsToItsTextAndAction() {
        let app = "Percolator"
        let cases: [(NotificationPermission, String, NotificationPermissionPresentation.Action, Bool)] = [
            (.notDetermined, "Notifications aren't set up", .requestPermission, true),
            (.denied, "Notifications are off", .openSystemSettings, true),
            (.provisional, "Notifications arrive quietly", .openSystemSettings, true),
            (.allowed, "Notifications are on", .openSystemSettings, false),
            (.alertsOff, "Banners are off", .openSystemSettings, true),
        ]
        #expect(cases.map(\.0) == NotificationPermission.allCases, "every state, in order")
        for (state, title, action, isProblem) in cases {
            let shown = NotificationPermissionPresentation(state, appName: app, settingsApp: .systemSettings)
            #expect(shown.title == title)
            #expect(shown.action == action)
            #expect(shown.isProblem == isProblem)
            #expect(!shown.detail.isEmpty)
            #expect(!shown.symbol.isEmpty)
        }
    }

    @Test func theTextNamesTheAppAndThePlatformsSettings() {
        let mac = NotificationPermissionPresentation(.denied, appName: "Percolator Dev", settingsApp: .systemSettings)
        #expect(mac.detail.contains("Percolator Dev"))
        #expect(mac.detail.contains("System Settings"))
        #expect(mac.actionTitle == "Open System Settings")
        let phone = NotificationPermissionPresentation(.denied, appName: "Percolator", settingsApp: .settings)
        #expect(phone.detail.contains("in Settings"))
        #expect(!phone.detail.contains("System Settings"))
        #expect(phone.actionTitle == "Open Settings")
        let ask = NotificationPermissionPresentation(.notDetermined, appName: "Percolator", settingsApp: .settings)
        #expect(ask.actionTitle == "Allow Notifications")
    }

    @Test func theProblemStatesSayWhatToTurnOn() {
        let quiet = NotificationPermissionPresentation(.provisional, appName: "Percolator", settingsApp: .systemSettings)
        #expect(quiet.detail.contains("Notification Center"))
        let bannersOff = NotificationPermissionPresentation(.alertsOff, appName: "Percolator", settingsApp: .settings)
        #expect(bannersOff.detail.contains("banners"))
    }
}
