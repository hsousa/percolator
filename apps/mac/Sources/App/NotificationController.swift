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
    var form: Form = .turn
    /// Names the source under the title; empty: none. Always set for a terminal's: its title is any text the terminal
    /// sent, so alone it could pose as an agent or host notification.
    var subtitle: String = ""

    /// Which of a session's notifications this is; each form has its own identifier, so none replaces another's.
    enum Form: Equatable, Sendable {
        /// The agent's turn notification (waiting, finished, stopped, limits): one per session.
        case turn
        /// A "long build/test job finished" notice (#192).
        case slot
        /// A terminal's OSC 9/777 notification (#194), one per terminal (nil: the daemon named none).
        case terminal(TerminalID?)
        /// A browser site approval is waiting (#321), one per session (a newer one replaces it).
        case site
    }

    var isSlot: Bool { form == .slot }

    /// One delivered turn notification per session per host: a later one replaces the earlier. Host-qualified, so equal
    /// session ids on two hosts never replace (or remove) each other's; never a pairing's form (`pairing-<id>`).
    /// A slot notice is `<host>|<session>|slot`, a terminal's `<host>|<session>|terminal|<terminal id or none>`.
    var identifier: String {
        switch form {
        case .turn: Self.identifier(host: host, session: sessionID)
        case .slot: Self.slotIdentifier(host: host, session: sessionID)
        case .terminal(let terminal): Self.terminalIdentifier(host: host, session: sessionID, terminal: terminal)
        case .site: Self.siteIdentifier(host: host, session: sessionID)
        }
    }

    static func identifier(host: HostRef, session: SessionID) -> String { "\(host.rawValue)|\(session.description)" }

    static func slotIdentifier(host: HostRef, session: SessionID) -> String { identifier(host: host, session: session) + "|slot" }

    static func siteIdentifier(host: HostRef, session: SessionID) -> String { identifier(host: host, session: session) + "|site" }

    static func terminalIdentifier(host: HostRef, session: SessionID, terminal: TerminalID?) -> String {
        terminalPrefix(host: host, session: session) + (terminal?.description ?? "none")
    }

    /// What every terminal notification of the session starts with (terminal ids are open-ended: matched by prefix).
    static func terminalPrefix(host: HostRef, session: SessionID) -> String {
        identifier(host: host, session: session) + "|terminal|"
    }

    /// What posting this removes first: a turn notification replaces the session's earlier forms (the bare pre-upgrade
    /// id); a slot or terminal notice removes nothing (it replaces only an earlier one of its own, by identifier).
    var staleIdentifiers: [String] {
        form == .turn ? Self.deliveredIdentifiers(host: host, session: sessionID).filter { $0 != identifier } : []
    }

    /// What reading a session removes by fixed identifier: its turn notification (every form) and its slot notice.
    /// Its terminal notifications are removed by the identifiers the controller tracked (`deliveredTerminals`).
    static func readIdentifiers(host: HostRef, session: SessionID) -> [String] {
        deliveredIdentifiers(host: host, session: session)
            + [slotIdentifier(host: host, session: session), siteIdentifier(host: host, session: session)]
    }

    /// Whether `identifier` is a terminal notification of the session (any of its terminals).
    static func isTerminal(_ identifier: String, host: HostRef, session: SessionID) -> Bool {
        identifier.hasPrefix(terminalPrefix(host: host, session: session))
    }

    /// Whether losing the session removes the delivered notification `identifier`: every form, terminal
    /// notifications of any of its terminals included.
    static func isRead(_ identifier: String, host: HostRef, session: SessionID) -> Bool {
        readIdentifiers(host: host, session: session).contains(identifier)
            || isTerminal(identifier, host: host, session: session)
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
            host: host, hostName: hostName, sessionID: notice.sessionID, title: title, body: body, form: .slot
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

    /// A terminal's notification: its own title (else the session's name, else "Terminal") over its body. Both are the
    /// daemon-sanitized text the terminal sent, shown as plain text.
    static func terminal(from notification: SessionNotification, host: HostRef, hostName: String?) -> NotificationContent {
        let supplied = [notification.title, notification.sessionName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        var title = supplied ?? String(localized: "Terminal")
        let name = notification.sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        var subtitle = name.isEmpty ? String(localized: "Terminal") : String(localized: "\(name) · Terminal")
        if let hostName {
            title = "\(hostName) · \(title)"
            subtitle = "\(hostName) · \(subtitle)"
        }
        return NotificationContent(
            host: host, hostName: hostName, sessionID: notification.sessionID, title: title,
            body: notification.body ?? "", form: .terminal(notification.terminalID), subtitle: subtitle
        )
    }

    /// A browser site approval (#321): "Allow <site>?" over the session and project it is for. The site is the daemon's
    /// validated host; tapping opens the session (where the sheet is).
    static func site(from notification: SessionNotification, host: HostRef, hostName: String?) -> NotificationContent {
        let site = notification.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var title = site.isEmpty ? String(localized: "Allow this site?") : String(localized: "Allow \(site)?")
        let name = notification.sessionName
        var body = notification.projectName.isEmpty ? name : "\(name) · \(notification.projectName)"
        if let hostName {
            title = "\(hostName) · \(title)"
            body = "\(hostName) · \(body)"
        }
        return NotificationContent(
            host: host, hostName: hostName, sessionID: notification.sessionID, title: title, body: body, form: .site)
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
        case .terminal: return terminal(from: notification, host: host, hostName: hostName)
        case .browserApproval: return site(from: notification, host: host, hostName: hostName)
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
    /// One notification per session per host at a time: a later one for the same session replaces the earlier (a slot
    /// notice replaces only a slot notice, a terminal's only that terminal's).
    func post(_ content: NotificationContent) async
    /// Removes the session's turn notification (every form) and its slot notice; never a terminal's (cheap: no scan).
    func removeDelivered(host: HostRef, session: SessionID) async
    /// Removes the delivered notifications with exactly these identifiers; fire-and-forget (no delivered-list fetch).
    func removeDelivered(identifiers: [String])
    /// Removes every delivered terminal notification of the session by scanning the delivered list (ids not tracked:
    /// a gone session, or ones from an earlier process).
    func removeDeliveredTerminals(host: HostRef, session: SessionID) async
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

/// Posts one host's notifications and keeps the unread flag honest: whatever a window is showing is read. The daemon
/// decides what is news (`notifications.subscribe`, #177): this consumes the store's `notificationEvents`, sends the
/// store its filter (the kinds the person wants, the sessions windows show) whenever either changes, and from the
/// store's sessions reads what is on screen and removes what a gone session or an approval answered elsewhere left
/// delivered. The daemon clears `unread` only on `markSeen` or a new turn, so every snapshot re-reads what is being
/// viewed: a turn that ends while the session is on screen flips `unread` and is cleared again here. One per host
/// (`HostScope`): its notifications carry `host`, and `viewing` is what windows show on that host only.
@MainActor
final class NotificationController {
    private(set) var center: any NotificationPosting
    let host: HostRef
    /// The host's current name for a remote (read per post, so a rename shows); nil for This Mac.
    private let hostName: @MainActor () -> String?
    private let projects: @MainActor () -> [Project]
    /// The host's sessions (the store's mirror): a notification or slot notice for a session it lacks is not posted.
    private let sessions: @MainActor () -> [SessionID: Session]
    /// The sessions the key window of the active app shows on this host. Observed (read inside `Observations`): a
    /// change re-sends the store's filter.
    private let viewing: @MainActor () -> Set<SessionID>
    /// The kinds the person wants (`NotificationSettings`); observed like `viewing`. Empty asks the daemon for none.
    private let kinds: @MainActor () -> Set<NotificationKind>
    private let markSeen: @MainActor (SessionID) async -> Void
    /// The sessions of the last connected snapshot. A disconnect keeps it (only connected snapshots are read, and the
    /// store keeps its sessions meanwhile), so a session the next Welcome lacks was removed while away.
    private var known: Set<SessionID>?
    /// The request each delivered Allow / Deny notification answers, by session, and whether the mirror has shown it
    /// since (a push can overtake the upsert carrying its request: until the mirror shows it, its absence there is
    /// lag, not an answer). Cleared with the notification (removed, read, replaced, session gone).
    private var deliveredApprovals: [SessionID: DeliveredApproval] = [:]
    /// The identifiers of the terminal notifications posted per session (a set: the same terminal replaces its own), so
    /// reading removes them by identifier without fetching the delivered list. Cleared when removed.
    private var deliveredTerminals: [SessionID: Set<String>] = [:]
    /// Sessions with a delivered site-approval banner, and whether the mirror has shown a pending approval for the session
    /// since (the push can overtake the `browser.approval` event: until then absence is lag, not an answer).
    private var deliveredSites: [SessionID: Bool] = [:]
    /// The sessions the store has a pending browser approval for.
    private let siteSessions: @MainActor () -> Set<SessionID>
    private var task: Task<Void, Never>?
    private var eventsTask: Task<Void, Never>?
    private var filterTask: Task<Void, Never>?
    /// `follow(events:filter:)` ran: an `AsyncStream` takes one consumer, so never a second (not after `stop()` either).
    private var followed = false
    /// `stop()` ran: for good, so a later `observe(_:)` does nothing (its events could not be followed again).
    private var stopped = false
    /// The queue's last live snapshot; nil while it isn't live (a disconnect is never "everything finished").
    private var previousSlots: SlotSnapshot?
    private var slotsTask: Task<Void, Never>?

    init(
        center: any NotificationPosting = NullNotificationCenter(),
        host: HostRef,
        hostName: @escaping @MainActor () -> String?,
        projects: @escaping @MainActor () -> [Project],
        sessions: @escaping @MainActor () -> [SessionID: Session],
        viewing: @escaping @MainActor () -> Set<SessionID>,
        kinds: @escaping @MainActor () -> Set<NotificationKind>,
        markSeen: @escaping @MainActor (SessionID) async -> Void,
        siteSessions: @escaping @MainActor () -> Set<SessionID> = { [] }
    ) {
        self.siteSessions = siteSessions
        self.center = center
        self.host = host
        self.hostName = hostName
        self.projects = projects
        self.sessions = sessions
        self.viewing = viewing
        self.kinds = kinds
        self.markSeen = markSeen
    }

    /// Swaps in the real centre once the app can handle its clicks.
    func useCenter(_ center: any NotificationPosting) { self.center = center }

    /// Follows `store` from now on: its notification events, its filter, and its sessions (reads, removals). Once:
    /// a second call, or one after `stop()`, does nothing (a replaced store gets a new controller, `HostScope`).
    func observe(_ store: DaemonStore) {
        guard task == nil, !stopped else { return }
        // Weak: a scope dropped without `stop()` must not be kept alive (its store following) by these loops.
        let states = Observations { [weak store] in
            store.map { ($0.connection, $0.sessionsByID, Set($0.pendingBrowserApprovals.map(\.sessionID))) }
        }
        task = Task { [weak self] in
            for await state in states {
                guard let self, let (connection, sessions, sites) = state else { return }
                // Only a connected mirror says what is gone (a disconnect keeps the sessions; the next Welcome replaces them).
                if case .connected = connection {
                    await self.sessionsChanged(sessions)
                    self.sitesChanged(sites)
                }
            }
        }
        follow(events: store.notificationEvents) { [weak store] kinds, viewing in
            guard let store else { return false }
            store.setNotificationFilter(kinds: kinds, viewing: viewing)
            return true
        }
    }

    /// Consumes `events` (the store's one `notificationEvents` consumer; it ends when the store closes) and hands
    /// `filter` the kinds and the viewing set now and whenever either changes; `filter` returns false once its target
    /// is gone, which ends that loop (as does this controller going). Once per controller; `stop()` ends both.
    func follow(
        events: AsyncStream<SessionNotification>,
        filter: @escaping @MainActor (Set<NotificationKind>, Set<SessionID>) -> Bool
    ) {
        guard !followed else { return }
        followed = true
        eventsTask = Task { [weak self] in
            for await notification in events {
                guard let self else { return }
                await self.receive(notification)
            }
        }
        let kinds = kinds
        let viewing = viewing
        let inputs = Observations { (kinds(), viewing()) }
        filterTask = Task { [weak self] in
            defer { self?.filterTask = nil }
            for await (kinds, viewing) in inputs {
                guard self != nil, filter(kinds, viewing) else { return }
            }
        }
    }

    /// One notification the daemon pushed: posted unless a window started showing its session since the filter was
    /// sent, or the mirror no longer has the session (removed meanwhile: a click would open nothing).
    func receive(_ notification: SessionNotification) async {
        let id = notification.sessionID
        guard !viewing().contains(id), sessions()[id] != nil else { return }
        // A later turn post for the session replaces the delivered one (same identifier), approval or not; a terminal
        // notification has its own identifier and leaves a delivered approval (and its tracking) alone.
        if notification.kind != .terminal, notification.kind != .browserApproval {
            deliveredApprovals[id] = notification.approval.map {
                DeliveredApproval(request: $0.request, shown: Self.approvalRequestID(in: sessions()[id]) == $0.request)
            }
        }
        let content = NotificationContent.make(from: notification, host: host, hostName: hostName())
        if notification.kind == .browserApproval { deliveredSites[id] = siteSessions().contains(id) }
        if notification.kind == .terminal { deliveredTerminals[id, default: []].insert(content.identifier) }
        await center.post(content)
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
        let sessions = sessions()
        for notice in notices {
            // A session the mirror doesn't know (not synced yet, or gone) has nothing to open: skipped.
            guard let session = sessions[notice.sessionID] else { continue }
            let project = projects.first { $0.id == session.projectID }?.name ?? ""
            await center.post(NotificationContent.make(
                from: notice, sessionName: session.name, projectName: project, host: host, hostName: name))
        }
    }

    #if DEBUG
    /// For tests: following a store's sessions (between `observe` and `stop`).
    var isObserving: Bool { task != nil }
    /// For tests: consuming notification events (between `follow`/`observe` and `stop`).
    var isFollowingEvents: Bool { eventsTask != nil }
    /// For tests: sending the filter (from `follow`/`observe` until `stop` or the filter's target is gone).
    var isSendingFilter: Bool { filterTask != nil }
    /// For tests: following a slot queue (between `observe(slots:)` and `stop`).
    var isObservingSlots: Bool { slotsTask != nil }
    #endif

    /// For good: the event consumer, the filter and the session and queue loops end.
    func stop() {
        stopped = true
        task?.cancel()
        task = nil
        eventsTask?.cancel()
        eventsTask = nil
        filterTask?.cancel()
        filterTask = nil
        slotsTask?.cancel()
        slotsTask = nil
        previousSlots = nil
    }

    /// The host was removed: its delivered notifications point at nothing any more.
    func removeAllDelivered() async {
        deliveredTerminals = [:]
        deliveredSites = [:]
        await center.removeAllDelivered(host: host)
    }

    /// A connected snapshot of the sessions: removes what a gone session (its project removed) or an approval answered
    /// elsewhere left delivered, then reads what is being looked at.
    func sessionsChanged(_ current: [SessionID: Session]) async {
        let vanished = known.map { $0.subtracting(current.keys) } ?? []
        known = Set(current.keys)
        // Every delivered notification (finished, waiting, approval, limit) of a gone session: a click would open nothing.
        for id in vanished.sorted(by: { $0.description < $1.description }) {
            deliveredApprovals[id] = nil
            deliveredTerminals[id] = nil
            deliveredSites[id] = nil
            await center.removeDelivered(host: host, session: id)
            // Its terminals' ids may predate this process or this controller: scan the delivered list.
            await center.removeDeliveredTerminals(host: host, session: id)
        }
        await removeAnsweredApprovals(in: current)
        await read(viewing(), in: current)
    }

    /// Removes a delivered Allow / Deny notification whose request the mirror showed and no longer shows as the
    /// session's current approval (answered elsewhere, the session left `.waiting`, or another request came first; the
    /// daemon pushes that one, posted anew). A request the mirror hasn't shown yet (its push overtook the upsert) stays.
    private func removeAnsweredApprovals(in current: [SessionID: Session]) async {
        let ids = deliveredApprovals.keys.sorted { $0.description < $1.description }
        for id in ids {
            // Re-read after each await: an event posted meanwhile may have replaced the delivered request.
            guard let delivered = deliveredApprovals[id] else { continue }
            if Self.approvalRequestID(in: current[id]) == delivered.request {
                deliveredApprovals[id]?.shown = true
                continue
            }
            guard delivered.shown else { continue }
            deliveredApprovals[id] = nil
            await center.removeDelivered(host: host, session: id)
        }
    }

    /// A connected snapshot of the sessions with a pending browser approval: retracts a delivered site banner once the
    /// session has none left (answered, timed out or resolved anywhere, or a reconnect replayed nothing). A banner whose
    /// request the mirror never showed stays (its event is behind the push).
    func sitesChanged(_ pending: Set<SessionID>) {
        for (id, shown) in deliveredSites.sorted(by: { $0.key.description < $1.key.description }) {
            if pending.contains(id) {
                deliveredSites[id] = true
            } else if shown {
                deliveredSites[id] = nil
                center.removeDelivered(identifiers: [NotificationContent.siteIdentifier(host: host, session: id)])
            }
        }
    }

    private struct DeliveredApproval {
        let request: String
        /// The mirror has shown `request` as the session's current approval since it was posted.
        var shown: Bool
    }

    /// The request id of a waiting `session`'s first pending request (`Session.firstPendingRequest`) when that is a tool
    /// approval; nil otherwise (not waiting, nothing pending, or a question first).
    private static func approvalRequestID(in session: Session?) -> String? {
        guard let session, session.status == .waiting, let first = session.firstPendingRequest,
              first.request.kind == .approval else { return nil }
        return first.request.requestID
    }

    /// A window started (or stopped) showing a session, or the app became active.
    func viewingChanged(_ current: [SessionID: Session]) async {
        await read(viewing(), in: current)
    }

    private func read(_ shown: Set<SessionID>, in current: [SessionID: Session]) async {
        for id in shown {
            deliveredApprovals[id] = nil
            deliveredSites[id] = nil
            await center.removeDelivered(host: host, session: id)
            // Tracked ids only; terminal notifications from an earlier process stay until the session is gone.
            if let terminals = deliveredTerminals.removeValue(forKey: id) {
                center.removeDelivered(identifiers: terminals.sorted())
            }
            if current[id]?.unread == true { await markSeen(id) }
        }
    }
}
