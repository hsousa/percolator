import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// A session on one host. Session ids are qualified by the daemon's `HostID`, which isn't unique across Macs, so
/// anything that names a session across hosts (a window's viewing report, a notification click) carries the host too.
struct HostSession: Hashable, Sendable {
    let host: HostRef
    let session: SessionID
}

struct NotificationContent: Equatable, Sendable {
    let host: HostRef
    /// The host's name for a remote host; nil for This Mac (its wording is unchanged).
    let hostName: String?
    let sessionID: SessionID
    let title: String
    let body: String

    /// One delivered notification per session per host: a later one replaces the earlier. Host-qualified, so equal
    /// session ids on two hosts never replace (or remove) each other's; never a pairing's form (`pairing-<id>`).
    var identifier: String { Self.identifier(host: host, session: sessionID) }

    static func identifier(host: HostRef, session: SessionID) -> String { "\(host.rawValue)|\(session.description)" }

    /// Every identifier a delivered notification for this session on this host may have: the host-qualified one, and
    /// for This Mac also the bare session id a build from before remote hosts used (only This Mac posted then).
    static func deliveredIdentifiers(host: HostRef, session: SessionID) -> [String] {
        let qualified = identifier(host: host, session: session)
        return host == .local ? [qualified, session.description] : [qualified]
    }

    /// Whether `identifier` is a session notification of `host` (host-qualified form only: a removed host is always a
    /// remote, and remotes never had the bare form).
    static func isIdentifier(_ identifier: String, of host: HostRef) -> Bool {
        identifier.hasPrefix("\(host.rawValue)|")
    }

    /// What a click hands back (`NotificationClick`).
    var userInfo: [String: String] {
        [NotificationClick.hostKey: host.rawValue, NotificationClick.sessionKey: sessionID.description]
    }

    /// "Weekly limit reached. Resets at Wed 3:00 PM.": the reset time as the banner gives it (the weekday when it
    /// isn't today), two sentences localised separately.
    static func limitBody(
        kind: AgentLimit.Kind?, resetsAt: Date?, now: Date = .now,
        locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let reached = switch kind {
        case .session: String(localized: "Session limit reached.")
        case .weekly: String(localized: "Weekly limit reached.")
        case .other, nil: String(localized: "Usage limit reached.")
        }
        guard let resetsAt else { return reached }
        let time = LimitBannerModel.absolute(resetsAt, now: now, locale: locale, timeZone: timeZone)
        return reached + " " + String(localized: "Resets at \(time).")
    }

    static func make(from notification: SessionNotification, host: HostRef, hostName: String?) -> NotificationContent {
        var title = notification.projectName.isEmpty
            ? notification.sessionName : "\(notification.projectName) · \(notification.sessionName)"
        if let hostName { title = "\(hostName) · \(title)" }
        let body: String
        switch notification.kind {
        case .waiting: body = String(localized: "Waiting for you.")
        case .finished: body = String(localized: "Finished.")
        case .stopped: body = notification.detail ?? String(localized: "Stopped.")
        case .limitReached: body = limitBody(kind: notification.limitKind, resetsAt: notification.resetsAt)
        case .limitReset: body = String(localized: "Limit reset. You can continue.")
        }
        return NotificationContent(
            host: host, hostName: hostName, sessionID: notification.sessionID, title: title, body: body
        )
    }
}

/// What a clicked notification asks for, read from its userInfo.
enum NotificationClick: Equatable, Sendable {
    /// Show this session on this host.
    case session(HostSession)
    /// Show this (This Mac's) pairing request's prompt.
    case pairing(String)

    static let hostKey = "host"
    static let sessionKey = "session"
    static let pairingKey = "pairing"

    /// nil for anything that isn't ours. A session notification without a readable host (delivered by a build from
    /// before remote hosts) is This Mac's: only This Mac posted then.
    init?(userInfo: [AnyHashable: Any]) {
        if let pairing = userInfo[Self.pairingKey] as? String {
            self = .pairing(pairing)
            return
        }
        guard let raw = userInfo[Self.sessionKey] as? String, let session = SessionID(string: raw) else { return nil }
        let host = (userInfo[Self.hostKey] as? String).flatMap(HostRef.init(rawValue:)) ?? .local
        self = .session(HostSession(host: host, session: session))
    }
}

/// A device asking to pair with this Mac (the local daemon's pending pairing).
struct PairingNotificationContent: Equatable, Sendable {
    let id: String
    let title: String
    let body: String

    /// Never a session notification's form (`<host>|<session>`), so a pairing never replaces a session's notification.
    var identifier: String { Self.identifier(for: id) }

    static func identifier(for id: String) -> String { "pairing-\(id)" }

    /// What a click hands back (`NotificationClick.pairing`).
    var userInfo: [String: String] { [NotificationClick.pairingKey: id] }

    static func make(from info: PairingInfo) -> PairingNotificationContent {
        // The daemon already sanitized the name (`DeviceName.sanitized`).
        let device = info.deviceName ?? String(localized: "A device")
        return PairingNotificationContent(
            id: info.id,
            title: String(localized: "Device pairing request"),
            body: String(localized: "\(device) wants to connect. Code \(info.code).")
        )
    }
}

/// What the controller needs from the system's notification centre. `UserNotificationCenter` is the real one.
protocol NotificationPosting: Sendable {
    func requestAuthorization() async
    /// One notification per session per host at a time: a later one for the same session replaces the earlier.
    func post(_ content: NotificationContent) async
    func removeDelivered(host: HostRef, session: SessionID) async
    /// Removes every delivered session notification of `host` (the host was removed).
    func removeAllDelivered(host: HostRef) async
    /// One notification per pairing request; clicking it shows the pairing prompt.
    func postPairing(_ content: PairingNotificationContent) async
    func removePairing(id: String) async
}

/// Posts a notification when a device asks to pair with this Mac and the person can't see its prompt (the app is in
/// the background, or no window can show it: `PairingPromptState.needsNotification`), once per pairing, and removes
/// it once that pairing is resolved (approved, denied or expired, here or elsewhere) or replaced.
@MainActor
final class PairingNotifier {
    private var center: any NotificationPosting
    /// Every pairing posted: each is news once, even if a stale status brings it back.
    private var posted: Set<String> = []
    /// The pairing whose notification is delivered.
    private var delivered: String?

    init(center: any NotificationPosting = NullNotificationCenter()) {
        self.center = center
    }

    /// Swaps in the real centre once the app can handle its clicks.
    func useCenter(_ center: any NotificationPosting) { self.center = center }

    /// The local store's pending pairing changed, or whether its prompt can be seen did (`notify`: it can't).
    func update(_ pending: PairingInfo?, notify: Bool) async {
        if let delivered, delivered != pending?.id {
            self.delivered = nil
            await center.removePairing(id: delivered)
        }
        guard let pending, notify, posted.insert(pending.id).inserted else { return }
        delivered = pending.id
        await center.postPairing(PairingNotificationContent.make(from: pending))
    }
}

/// Turns one host's session changes into notifications and keeps the unread flag honest: whatever a window is
/// showing is read. Decisions are `NotificationPolicy`'s; this only observes, posts and tells the daemon. The daemon
/// clears `unread` only on `markSeen` or a new turn, so every snapshot re-reads what is being viewed: a turn that
/// ends while the session is on screen flips `unread` and is cleared again here. One per host (`HostScope`): its
/// notifications carry `host`, and `viewing` is what windows show on that host only.
@MainActor
final class NotificationController {
    private(set) var center: any NotificationPosting
    let host: HostRef
    /// The host's current name for a remote (read per post, so a rename shows); nil for This Mac.
    private let hostName: @MainActor () -> String?
    private let projects: @MainActor () -> [Project]
    private let viewing: @MainActor () -> Set<SessionID>
    private let markSeen: @MainActor (SessionID) async -> Void
    private var previous: [SessionID: Session]?
    /// When `previous` was taken (this Mac's clock), so a limit reset is only news if that limit was in force then.
    private var previousAt: Date?
    private var task: Task<Void, Never>?

    init(
        center: any NotificationPosting = NullNotificationCenter(),
        host: HostRef,
        hostName: @escaping @MainActor () -> String?,
        projects: @escaping @MainActor () -> [Project],
        viewing: @escaping @MainActor () -> Set<SessionID>,
        markSeen: @escaping @MainActor (SessionID) async -> Void
    ) {
        self.center = center
        self.host = host
        self.hostName = hostName
        self.projects = projects
        self.viewing = viewing
        self.markSeen = markSeen
    }

    /// Swaps in the real centre once the app can handle its clicks.
    func useCenter(_ center: any NotificationPosting) { self.center = center }

    /// Asks for permission once and follows `store`'s sessions from now on.
    func observe(_ store: DaemonStore) {
        guard task == nil else { return }
        // Observing starts at once: a pending permission prompt must not delay the baseline.
        task = Task { [weak self] in
            Task { await self?.center.requestAuthorization() }
            for await (connection, sessions) in Observations({ (store.connection, store.sessionsByID) }) {
                guard let self else { return }
                if case .connected = connection {
                    await self.sync(sessions)
                } else {
                    // The next Welcome replaces every session wholesale: what changed meanwhile is baseline, not news.
                    self.resetBaseline()
                }
            }
        }
    }

    /// Forgets the last snapshot, so the next `sync` is a baseline again (nothing is posted for it).
    func resetBaseline() { previous = nil }

    #if DEBUG
    /// For tests: following a store (between `observe` and `stop`).
    var isObserving: Bool { task != nil }
    #endif

    func stop() {
        task?.cancel()
        task = nil
    }

    /// The host was removed: its delivered notifications point at nothing any more.
    func removeAllDelivered() async {
        await center.removeAllDelivered(host: host)
    }

    /// Applies one new snapshot of the sessions: posts what is news, then reads what is being looked at.
    func sync(_ current: [SessionID: Session]) async {
        let shown = viewing()
        let now = Date()
        let news = NotificationPolicy.notifications(
            from: previous, at: previousAt, to: current, projects: projects(), viewing: shown, now: now)
        previous = current
        previousAt = now
        let name = news.isEmpty ? nil : hostName()
        for notification in news {
            await center.post(NotificationContent.make(from: notification, host: host, hostName: name))
        }
        await read(shown, in: current)
    }

    /// A window started (or stopped) showing a session, or the app became active.
    func viewingChanged(_ current: [SessionID: Session]) async {
        await read(viewing(), in: current)
    }

    private func read(_ shown: Set<SessionID>, in current: [SessionID: Session]) async {
        for id in shown {
            await center.removeDelivered(host: host, session: id)
            if current[id]?.unread == true { await markSeen(id) }
        }
    }
}
