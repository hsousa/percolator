import XCTest

/// Settings > Notifications (#105): the pane opens from the App group. Under `-UITesting` the app has no real
/// notification centre, so the pane says so; the per-state wording is PercolatorUI's (`NotificationPermissionTests`)
/// and the live states (prompt, System Settings link) are manual checks.
final class NotificationsSettingsUITests: PercolatorUITestCase {
    func testNotificationsPaneOpensFromSettings() throws {
        launchApp()
        openSettings(tab: "Notifications", pane: "notifications-permission-unavailable")
    }
}
