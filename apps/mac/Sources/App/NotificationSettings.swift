import Observation
import PercolatorProtocol
import PercolatorUI

/// The kinds of host notifications the app asks every host for (`DaemonStore.setNotificationFilter`, through each
/// `NotificationController`). The person's setting is the system's: every kind while macOS lets Percolator post, none
/// once they turned its notifications off in System Settings (or declined the prompt), so no daemon pushes what would
/// never show. Without a real centre (UI tests, hosted unit tests: nothing is posted) none either. Observed: a change
/// re-sends every host's filter. `permission` feeds Settings ▸ Notifications (#105).
@MainActor @Observable
final class NotificationSettings {
    private(set) var kinds: Set<NotificationKind>
    /// The system's state; nil without a real centre (nothing to show or ask).
    private(set) var permission: NotificationPermission?

    init(allowed: Bool) {
        kinds = Self.kinds(allowed: allowed)
    }

    /// The system's answer (`UserNotificationCenter.permission`), read at launch and whenever the app becomes active
    /// (the person may have changed it in System Settings meanwhile).
    func update(permission: NotificationPermission) {
        if permission != self.permission { self.permission = permission }
        let new = Self.kinds(allowed: permission.allowsPosting)
        if new != kinds { kinds = new }
    }

    private static func kinds(allowed: Bool) -> Set<NotificationKind> {
        allowed ? Set(NotificationKind.allCases) : []
    }
}
