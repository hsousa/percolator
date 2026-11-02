import Foundation
import Observation
import os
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
    /// The tool approval the notification's Allow / Deny answer; nil: no actions.
    var approval: ApprovalRef?
    /// A "long build/test job finished" notice (#192): its own identifier, so it never replaces (or is replaced by) the
    /// session's turn notification.
    var isSlot = false

    /// One delivered notification per session per host: a later one replaces the earlier. Host-qualified, so equal
    /// session ids on two hosts never replace (or remove) each other's; never a pairing's form (`pairing-<id>`).
    /// A slot notice is `<host>|<session>|slot`.
    var identifier: String {
        isSlot ? Self.slotIdentifier(host: host, session: sessionID) : Self.identifier(host: host, session: sessionID)
    }

    static func identifier(host: HostRef, session: SessionID) -> String { "\(host.rawValue)|\(session.description)" }

    static func slotIdentifier(host: HostRef, session: SessionID) -> String { identifier(host: host, session: session) + "|slot" }

    /// What posting this removes first: a turn notification replaces the session's earlier forms (the bare pre-upgrade
    /// id); a slot notice removes nothing (it replaces only an earlier slot notice, by its own identifier).
    var staleIdentifiers: [String] {
        isSlot ? [] : Self.deliveredIdentifiers(host: host, session: sessionID).filter { $0 != identifier }
    }

    /// What reading a session removes: its turn notification (every form) and its slot notice.
    static func readIdentifiers(host: HostRef, session: SessionID) -> [String] {
        deliveredIdentifiers(host: host, session: session) + [slotIdentifier(host: host, session: session)]
    }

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

    /// `demo` (`Studio · demo` on a remote) over `main · test --ui finished (waited 5m, ran 10m)`. The daemon doesn't know
    /// the job's exit status: the text never claims success.
    static func make(
        from notice: SlotFinishedNotice, sessionName: String, projectName: String, host: HostRef, hostName: String?
    ) -> NotificationContent {
        var title = projectName.isEmpty ? sessionName : projectName
        if let hostName { title = "\(hostName) · \(title)" }
        let waited = SlotStatus.age(notice.waited)
        let ran = SlotStatus.age(notice.ran)
        let body = String(localized: "\(sessionName) · \(notice.label) finished (waited \(waited), ran \(ran))")
        return NotificationContent(
            host: host, hostName: hostName, sessionID: notice.sessionID, title: title, body: body, isSlot: true
        )
    }

    /// What a click hands back (`NotificationClick`).
    var userInfo: [String: String] {
        var info = [NotificationClick.hostKey: host.rawValue, NotificationClick.sessionKey: sessionID.description]
        if let approval {
            info[NotificationAction.agentKey] = approval.agent.description
            info[NotificationAction.requestKey] = approval.request
        }
        return info
    }

    /// The system category carrying Allow / Deny; set only with an `approval`.
    var categoryIdentifier: String? { approval == nil ? nil : NotificationAction.approvalCategory }

    /// "Approval needed: Bash · touch x" (the detail clipped), or just the tool.
    static func approvalBody(tool: String, detail: String?) -> String {
        guard let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else {
            return String(localized: "Approval needed: \(tool)")
        }
        let short = detail.count > 120 ? String(detail.prefix(120)) + "…" : detail
        return String(localized: "Approval needed: \(tool) · \(short)")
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
        case .waiting:
            body = notification.approval != nil
                ? approvalBody(tool: notification.tool ?? String(localized: "a tool"), detail: notification.detail)
                : String(localized: "Waiting for you.")
        case .finished: body = String(localized: "Finished.")
        case .stopped: body = notification.detail ?? String(localized: "Stopped.")
        case .limitReached: body = limitBody(kind: notification.limitKind, resetsAt: notification.resetsAt)
        case .limitReset: body = String(localized: "Limit reset. You can continue.")
        }
        return NotificationContent(
            host: host, hostName: hostName, sessionID: notification.sessionID, title: title, body: body,
            approval: notification.approval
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

/// Something that answers a pending request (`DaemonStore`); a seam for tests.
@MainActor
protocol ApprovalAnswering {
    func respondToPending(session: SessionID, requestID: String, decision: PermissionDecision) async throws -> PendingResponse
    /// The id of the session's current pending request (`Session.firstPendingRequest`, any kind), nil when none.
    func currentRequestID(session: SessionID) -> String?
    /// Waits up to `timeout` for the store to have a snapshot; true once it has.
    func waitUntilLoaded(timeout: Duration) async -> Bool
}

extension DaemonStore: ApprovalAnswering {
    func waitUntilLoaded(timeout: Duration) async -> Bool { await waitUntilConnected(timeout: timeout) }
}

/// Answers an approval from a notification's Allow / Deny on the right host's store, then removes the delivered
/// notification unless a newer request is pending now. An unknown host does nothing; a failed answer is logged and
/// keeps the notification (the session still waits). A store with no snapshot yet (the app launched in the background
/// for the action, or the host is reconnecting) is waited for up to `loadTimeout`, then asked once more; still not
/// loaded → the notification stays. A request already answered elsewhere is `.stale` (`respondToPending`): done.
@MainActor
struct ApprovalResponder {
    let resolve: @MainActor (HostRef) -> (any ApprovalAnswering)?
    let center: any NotificationPosting
    let loadTimeout: Duration
    private static let log = Logger(subsystem: "com.butitworks.percolator", category: "notifications")

    init(
        resolve: @escaping @MainActor (HostRef) -> (any ApprovalAnswering)?, center: any NotificationPosting,
        loadTimeout: Duration = .seconds(5)
    ) {
        self.resolve = resolve
        self.center = center
        self.loadTimeout = loadTimeout
    }

    func respond(host: HostRef, session: SessionID, request: String, allow: Bool) async {
        guard let answerer = resolve(host) else { return }
        let decision: PermissionDecision = allow ? .allow : .deny(message: nil)
        do {
            var result = try await answerer.respondToPending(session: session, requestID: request, decision: decision)
            if result == .notLoaded, await answerer.waitUntilLoaded(timeout: loadTimeout) {
                result = try await answerer.respondToPending(session: session, requestID: request, decision: decision)
            }
            guard result != .notLoaded else {
                Self.log.error("approval answer not sent: the host's state did not load in time")
                return
            }
        } catch {
            Self.log.error("approval answer failed: \(error)")
            return
        }
        // A stale tap (a newer request replaced this one) must not delete the newer request's notification.
        let current = answerer.currentRequestID(session: session)
        guard current == nil || current == request else { return }
        await center.removeDelivered(host: host, session: session)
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
    /// One notification per session per host at a time: a later one for the same session replaces the earlier (a slot
    /// notice replaces only a slot notice).
    func post(_ content: NotificationContent) async
    /// Removes the session's turn notification and its slot notice.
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
    /// The sessions of the last connected snapshot. Unlike `previous` a disconnect keeps it (`sync` runs only while
    /// connected, and the store keeps its sessions meanwhile), so a session the next Welcome lacks was removed while away.
    private var known: Set<SessionID>?
    private var task: Task<Void, Never>?
    /// The queue's last live snapshot; nil while it isn't live (a disconnect is never "everything finished").
    private var previousSlots: SlotSnapshot?
    private var slotsTask: Task<Void, Never>?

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

    /// Follows the host's build/test queue for "long job finished" notices (`SlotNotificationPolicy`).
    func observe(slots: SlotQueue) {
        guard slotsTask == nil else { return }
        // Weak: a queue (or scope) dropped without `stop()` must not be kept alive by this loop.
        let states = Observations { [weak slots] in slots.map { ($0.snapshot, $0.isLive) } }
        slotsTask = Task { [weak self] in
            for await state in states {
                guard let self, let (snapshot, isLive) = state else { return }
                await self.syncSlots(snapshot, isLive: isLive)
            }
        }
    }

    /// Applies one queue snapshot: posts a notice per long job of a session no window shows that finished since the
    /// last live one. A snapshot that isn't live resets the baseline.
    func syncSlots(_ snapshot: SlotSnapshot, isLive: Bool, now: Date = .now) async {
        guard isLive else {
            previousSlots = nil
            return
        }
        let notices = SlotNotificationPolicy.finished(previous: previousSlots, current: snapshot, viewing: viewing(), now: now)
        previousSlots = snapshot
        guard !notices.isEmpty else { return }
        let name = hostName()
        let projects = projects()
        for notice in notices {
            // A session the mirror doesn't know (not synced yet, or gone) has nothing to open: skipped.
            guard let session = previous?[notice.sessionID] else { continue }
            let project = projects.first { $0.id == session.projectID }?.name ?? ""
            await center.post(NotificationContent.make(
                from: notice, sessionName: session.name, projectName: project, host: host, hostName: name))
        }
    }

    /// Forgets the last snapshot, so the next `sync` is a baseline again (nothing is posted for it).
    func resetBaseline() { previous = nil }

    #if DEBUG
    /// For tests: following a store (between `observe` and `stop`).
    var isObserving: Bool { task != nil }
    /// For tests: following a slot queue (between `observe(slots:)` and `stop`).
    var isObservingSlots: Bool { slotsTask != nil }
    #endif

    func stop() {
        task?.cancel()
        task = nil
        slotsTask?.cancel()
        slotsTask = nil
        previousSlots = nil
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
        let old = previous
        previous = current
        previousAt = now
        let vanished = known.map { $0.subtracting(current.keys) } ?? []
        known = Set(current.keys)
        await removeVanished(vanished)
        await removeStale(from: old, to: current, posting: news, skipping: vanished)
        let name = news.isEmpty ? nil : hostName()
        for notification in news {
            await center.post(NotificationContent.make(from: notification, host: host, hostName: name))
        }
        await read(shown, in: current)
    }

    /// Removes every delivered notification (finished, waiting, approval, limit) of a session that is gone (its project
    /// was removed): clicking one would open a pane for nothing.
    private func removeVanished(_ vanished: Set<SessionID>) async {
        for id in vanished.sorted(by: { $0.description < $1.description }) {
            await center.removeDelivered(host: host, session: id)
        }
    }

    /// Removes the delivered Allow / Deny notification of a session whose approval was answered elsewhere, left
    /// `.waiting`, or was replaced by another request (that one's own notification, posted in this sync, replaces it).
    /// Sessions in `vanished` were cleared already.
    private func removeStale(
        from old: [SessionID: Session]?, to current: [SessionID: Session], posting news: [SessionNotification],
        skipping vanished: Set<SessionID>
    ) async {
        guard let old else { return }
        let reposted = Set(news.compactMap { $0.approval == nil ? nil : $0.sessionID })
        for (id, before) in old.sorted(by: { $0.key.description < $1.key.description }) where !vanished.contains(id) {
            guard let was = NotificationPolicy.approvalRequestID(in: before), !reposted.contains(id),
                  NotificationPolicy.approvalRequestID(in: current[id]) != was else { continue }
            await center.removeDelivered(host: host, session: id)
        }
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
