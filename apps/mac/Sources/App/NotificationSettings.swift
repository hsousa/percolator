import Observation
import PercolatorProtocol

/// The kinds of host notifications the app asks every host for (`DaemonStore.setNotificationFilter`, through each
/// `NotificationController`). The person's setting is the system's: every kind while macOS lets Percolator post, none
/// once they turned its notifications off in System Settings (or declined the prompt), so no daemon pushes what would
/// never show. Without a real centre (UI tests, hosted unit tests: nothing is posted) none either. Observed: a change
/// re-sends every host's filter.
@MainActor @Observable
final class NotificationSettings {
    private(set) var kinds: Set<NotificationKind>

    init(allowed: Bool) {
        kinds = Self.kinds(allowed: allowed)
    }

    /// The system's answer (`UserNotificationCenter.allowsNotifications`), read at launch and whenever the app becomes
    /// active (the person may have changed it in System Settings meanwhile).
    func update(allowed: Bool) {
        let new = Self.kinds(allowed: allowed)
        if new != kinds { kinds = new }
    }

    private static func kinds(allowed: Bool) -> Set<NotificationKind> {
        allowed ? Set(NotificationKind.allCases) : []
    }
}
