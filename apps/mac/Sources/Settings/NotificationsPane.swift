import PercolatorUI
import SwiftUI

/// Settings > Notifications (#105): whether macOS lets Percolator show notifications, and the one action that fixes
/// it (the prompt, or Percolator's page in System Settings ▸ Notifications). Wording: PercolatorUI
/// `NotificationPermissionPresentation`. Re-read whenever the app becomes active (`AppModel`).
struct NotificationsPane: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Form {
            Section {
                if let permission = app.notificationSettings.permission {
                    row(NotificationPermissionPresentation(permission, appName: FullDiskAccessNotice.thisAppName))
                } else {
                    Text("Percolator doesn't post notifications in this run.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("notifications-permission-unavailable")
                }
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ shown: NotificationPermissionPresentation) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Label(shown.title, systemImage: shown.symbol)
                .foregroundStyle(shown.isProblem ? Color.statusWaiting : Color.primary)
                .accessibilityIdentifier("notifications-permission")
            Text(shown.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(shown.actionTitle) { perform(shown.action) }
                .accessibilityIdentifier("notifications-permission-action")
        }
        .padding(.vertical, Spacing.xs)
    }

    private func perform(_ action: NotificationPermissionPresentation.Action) {
        switch action {
        case .requestPermission: app.requestNotificationPermission()
        case .openSystemSettings: NSWorkspace.shared.open(Self.systemSettingsURL)
        }
    }

    /// Percolator's own page in System Settings ▸ Notifications (falls back to the list for an unknown id).
    static var systemSettingsURL: URL {
        let id = Bundle.main.bundleIdentifier ?? ""
        // swiftlint:disable:next force_unwrapping
        return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")!
    }
}
