import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct NotificationSettingsTests {
    @Test func theSettingsAskForEveryKindOnlyWhileTheSystemAllowsNotifications() {
        let settings = NotificationSettings(allowed: false)
        #expect(settings.kinds.isEmpty)
        settings.update(allowed: true)
        #expect(settings.kinds == Set(NotificationKind.allCases))
        settings.update(allowed: false)
        #expect(settings.kinds.isEmpty)
    }
}
