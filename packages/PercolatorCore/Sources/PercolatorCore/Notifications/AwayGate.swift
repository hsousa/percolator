import Foundation
import PercolatorProtocol
import Synchronization

/// Whether the person is away from every Mac client (#1127, ADR 0033 routing): the push sender asks it per notification.
/// Fed by `client.activity` per connection; memory only, never stored, never sent anywhere. Every time is the gate's
/// clock when it heard something (a report's `idleSeconds` is relative), so no other machine's clock counts.
///
/// Away = every Mac connection that reported is away (none = away). A Mac is away when it can't show notifications;
/// when the phone was used (foregrounded or sent a prompt) at or after the Mac's last input; when locked and
/// `lockCountsAsAway` for a needs-you kind; or when its last input is `awayAfter` or longer ago. Its last input is
/// when an `active` report was heard (an `active` not refreshed within `ClientActivityRules.activeStaleAfter` stops
/// counting as present), else that minus `idleSeconds`.
final class AwayGate: PushRoutingGate {
    struct Settings: Sendable, Equatable {
        var awayAfter: Duration
        var lockCountsAsAway: Bool

        init(awayAfter: Duration, lockCountsAsAway: Bool) {
            self.awayAfter = awayAfter
            self.lockCountsAsAway = lockCountsAsAway
        }

        /// The global config's `push.awayAfterMinutes|lockCountsAsAway`, resolved.
        init(_ config: ResolvedConfig) {
            self.init(awayAfter: .seconds(config.pushAwayAfterMinutes * 60), lockCountsAsAway: config.pushLockCountsAsAway)
        }
    }

    /// One Mac's latest report; times are gate-clock offsets since the gate started.
    private struct Report {
        var activity: ClientActivityParams
        var heardAt: Duration
        /// The Mac's last input as of the report.
        var lastInput: Duration {
            activity.state == .active ? heardAt : heardAt - .seconds(activity.idleSeconds ?? 0)
        }
    }

    private struct State {
        var macs: [UUID: Report] = [:]
        var phoneUsedAt: Duration?
    }

    private let state = Mutex(State())
    private let settings: @Sendable () -> Settings
    /// The gate clock's time since the gate started.
    private let elapsed: @Sendable () -> Duration

    init<C: Clock<Duration>>(settings: @escaping @Sendable () -> Settings, clock: C = ContinuousClock()) {
        self.settings = settings
        let start = clock.now
        elapsed = { start.duration(to: clock.now) }
    }

    /// A `client.activity` from `connection`, a client of `kind`, heard now. Only Macs are kept; an iOS `active` is the
    /// phone in use; other kinds are ignored.
    func heard(_ activity: ClientActivityParams, kind: ClientKind, connection: UUID) {
        let now = elapsed()
        state.withLock { state in
            switch kind {
            case .mac: state.macs[connection] = Report(activity: activity, heardAt: now)
            case .ios where activity.state == .active: state.phoneUsedAt = now
            default: break
            }
        }
    }

    /// The phone was used now (a prompt from it).
    func phoneUsed() {
        let now = elapsed()
        state.withLock { $0.phoneUsedAt = now }
    }

    /// `connection` closed: its report goes.
    func connectionEnded(_ connection: UUID) {
        _ = state.withLock { $0.macs.removeValue(forKey: connection) }
    }

    func isAway(for kind: NotificationKind) -> Bool {
        let settings = settings()
        let now = elapsed()
        let needsYou = kind == .waiting || kind == .browserApproval
        return state.withLock { state in
            state.macs.values.allSatisfy { report in
                Self.isAway(report, phoneUsedAt: state.phoneUsedAt, needsYou: needsYou, settings: settings, now: now)
            }
        }
    }

    func isAway(device: String, kind: NotificationKind) async -> Bool {
        isAway(for: kind)
    }

    private static func isAway(_ report: Report, phoneUsedAt: Duration?, needsYou: Bool, settings: Settings, now: Duration) -> Bool {
        if report.activity.notificationsAllowed == false { return true }
        if let phoneUsedAt, phoneUsedAt >= report.lastInput { return true }
        let idleFor = now - report.lastInput
        switch report.activity.state {
        case .active:
            return idleFor >= ClientActivityRules.activeStaleAfter && idleFor >= settings.awayAfter
        case .locked where settings.lockCountsAsAway && needsYou:
            return true
        // `background` is a phone's report (never kept): a Mac sending it reads as idle.
        case .locked, .idle, .background:
            return idleFor >= settings.awayAfter
        }
    }
}
