import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct NotificationSettingsTests {
    @Test func theSettingsAskForEveryKindOnlyWhileTheSystemAllowsNotifications() {
        let settings = NotificationSettings(allowed: false)
        #expect(settings.kinds.isEmpty)
        #expect(settings.permission == nil, "no real centre yet: nothing to show")
        settings.update(permission: .allowed)
        #expect(settings.kinds == Set(NotificationKind.allCases))
        settings.update(permission: .denied)
        #expect(settings.kinds.isEmpty)
        #expect(settings.permission == .denied)
    }

    /// #105: banners off or quiet delivery still post (they land in Notification Center); the pane shows the state.
    @Test func aQuietOrBannerlessPermissionStillAsksForEveryKind() {
        let settings = NotificationSettings(allowed: false)
        for permission in [NotificationPermission.notDetermined, .provisional, .alertsOff] {
            settings.update(permission: permission)
            #expect(settings.kinds == Set(NotificationKind.allCases))
            #expect(settings.permission == permission)
        }
    }
}
