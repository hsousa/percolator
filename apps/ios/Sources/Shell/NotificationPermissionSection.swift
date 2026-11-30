import PercolatorUI
import SwiftUI
import UIKit
import UserNotifications

/// Settings ▸ Notifications (#105): whether iOS lets the app show notifications, and the one action that fixes it
/// (the prompt, or the app's page in Settings). Wording: PercolatorUI `NotificationPermissionPresentation`. Two rows
/// (a Form row holding a Button becomes one button and hides the state's id). The sheet reads the state (`read()`) on
/// appear and whenever the scene comes back (the person may have changed it in Settings meanwhile).
struct NotificationPermissionSection: View {
    let permission: NotificationPermission?
    let refresh: @MainActor () async -> Void

    var body: some View {
        Section("Notifications") {
            if let permission {
                let shown = NotificationPermissionPresentation(permission, appName: Self.appName)
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Label(shown.title, systemImage: shown.symbol)
                        .foregroundStyle(shown.isProblem ? Color.statusWaiting : Color.primary)
                    Text(shown.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, Spacing.xs)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.notifications.state")
                .id(IOSSettingsSection.notifications)
                Button(shown.actionTitle) { perform(shown.action) }
                    .accessibilityIdentifier("settings.notifications.action")
            } else {
                ProgressView()
                    .id(IOSSettingsSection.notifications)
            }
        }
    }

    private func perform(_ action: NotificationPermissionPresentation.Action) {
        switch action {
        case .requestPermission:
            Task {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
                await refresh()
            }
        case .openSystemSettings:
            guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
            UIApplication.shared.open(url)
        }
    }

    /// The system's current state for this app.
    static func read() async -> NotificationPermission {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return NotificationPermission(status: settings.authorizationStatus, alertStyle: settings.alertStyle)
    }

    private static var appName: String {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String) ?? "Percolator"
    }
}
