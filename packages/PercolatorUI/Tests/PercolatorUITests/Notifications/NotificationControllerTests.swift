import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import UserNotifications
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct NotificationControllerTests {
    static let host = HostID(rawValue: "h")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/", isGitRepository: false)
    static let id = SessionID(host: host, local: "s")
    static let allKinds = Set(NotificationKind.allCases)

    static func session(status: SessionStatus = .idle, unread: Bool = false) -> [SessionID: Session] {
        [id: Session(
            id: id, projectID: project.id, name: "main", workspace: .root, status: status, agents: [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0), unread: unread
        )]
    }

    /// Observable, so changing `viewing` or `kinds` reaches the controller's filter loop like the app's inputs do.
    @MainActor @Observable final class Rig {
        @ObservationIgnored let center: FakeCenter
        @ObservationIgnored let host: HostRef
        var hostName: String?
        var viewing: Set<SessionID> = []
        var kinds: Set<NotificationKind> = NotificationControllerTests.allKinds
        /// The store's mirror: one session by default.
        var sessions: [SessionID: Session] = NotificationControllerTests.session()
        var marked: [SessionID] = []
        /// Sessions with a pending browser approval in the store.
        var siteSessions: Set<SessionID> = []
        /// What the controller handed the store's filter, in order.
        var filters: [Filter] = []
        @ObservationIgnored lazy var controller = NotificationController(
            center: center, host: host, hostName: { [unowned self] in hostName },
            projects: { [NotificationControllerTests.project] }, sessions: { [unowned self] in sessions },
            viewing: { [unowned self] in viewing }, kinds: { [unowned self] in kinds },
            markSeen: { [unowned self] in marked.append($0) },
            siteSessions: { [unowned self] in siteSessions }
        )

        struct Filter: Equatable {
            let kinds: Set<NotificationKind>
            let viewing: Set<SessionID>
        }

        init(center: FakeCenter = FakeCenter(), host: HostRef = .local, hostName: String? = nil) {
            self.center = center
            self.host = host
            self.hostName = hostName
        }

        /// Follows `events` with a filter that records what it is handed.
        func follow(_ events: AsyncStream<SessionNotification>) {
            controller.follow(events: events) { [unowned self] kinds, viewing in
                filters.append(Filter(kinds: kinds, viewing: viewing))
                return true
            }
        }
    }

    // MARK: Events (#177)

    @Test func anEventForAnUnviewedSessionPostsOnce() async throws {
        let rig = Rig()
        let (events, continuation) = AsyncStream.makeStream(of: SessionNotification.self)
        rig.follow(events)
        continuation.yield(Self.notification(.waiting))
        try #require(await HostFixtures.eventually { rig.center.posted.count == 1 })
        #expect(rig.center.posted[0].sessionID == Self.id)
        #expect(rig.center.posted[0].title == "demo · main")
        #expect(rig.center.posted[0].body == "Waiting for you.")
        // Nothing else arrives: one event, one post.
        continuation.yield(Self.notification(.finished))
        #expect(await HostFixtures.eventually { rig.center.posted.count == 2 })
        #expect(rig.center.posted.map(\.body) == ["Waiting for you.", "Finished."])
        rig.controller.stop()
    }

    @Test func theFilterCarriesTheViewingSetAndAChangeResendsIt() async {
        let rig = Rig()
        rig.viewing = [Self.id]
        rig.follow(AsyncStream { _ in })
        #expect(await HostFixtures.eventually { rig.filters == [Rig.Filter(kinds: Self.allKinds, viewing: [Self.id])] })
        rig.viewing = []
        #expect(await HostFixtures.eventually { rig.filters.last == Rig.Filter(kinds: Self.allKinds, viewing: []) })
        rig.viewing = [Self.id, Self.otherID]
        #expect(await HostFixtures.eventually { rig.filters.last?.viewing == [Self.id, Self.otherID] })
        #expect(rig.controller.isSendingFilter)
        rig.controller.stop()
        #expect(!rig.controller.isSendingFilter)
        // Stopped: a change sends nothing, not even after a while.
        let sent = rig.filters.count
        rig.viewing = []
        #expect(await staysFalse(for: .milliseconds(200)) { rig.filters.count != sent })
    }

    @Test func theFilterLoopEndsOnceItsTargetIsGone() async {
        let rig = Rig()
        let calls = Mutex(0)
        rig.controller.follow(events: AsyncStream { _ in }) { _, _ in
            calls.withLock { $0 += 1 }
            // The store is gone: no more filters.
            return false
        }
        #expect(await HostFixtures.eventually { calls.withLock { $0 } == 1 })
        rig.viewing = [Self.id]
        #expect(await HostFixtures.eventually { !rig.controller.isSendingFilter })
        #expect(calls.withLock { $0 } == 1)
        rig.controller.stop()
    }

    @Test func kindsFollowTheSettingsAndDisabledOnesAreNotRequested() async {
        let rig = Rig()
        rig.kinds = [.waiting, .finished]
        rig.follow(AsyncStream { _ in })
        #expect(await HostFixtures.eventually { rig.filters.first?.kinds == [.waiting, .finished] })
        // Turned off (the system's setting): none asked for.
        rig.kinds = []
        #expect(await HostFixtures.eventually { rig.filters.last?.kinds == [] })
        #expect(!rig.filters.contains { $0.kinds.contains(.stopped) })
        rig.controller.stop()
    }

    @Test func aSessionBeingViewedIsNotPostedAndItsUnreadIsClearedInstead() async {
        let rig = Rig()
        rig.viewing = [Self.id]
        // The filter lags a turn behind the viewing set: an event already in flight is dropped here too.
        await rig.controller.receive(Self.notification(.finished))
        #expect(rig.center.posted.isEmpty)
        await rig.controller.sessionsChanged(Self.session(status: .idle, unread: true))
        #expect(rig.marked == [Self.id])
        #expect(rig.center.removed.contains(HostSession(host: .local, session: Self.id)))
    }

    @Test func aFinishedTurnInTheBackgroundPostsAndKeepsUnread() async {
        let rig = Rig()
        await rig.controller.receive(Self.notification(.finished))
        await rig.controller.sessionsChanged(Self.session(status: .idle, unread: true))
        #expect(rig.center.posted.count == 1)
        #expect(rig.marked.isEmpty)
        #expect(rig.center.removed.isEmpty)
    }

    @Test func aNotificationForASessionTheMirrorLacksIsNotPosted() async {
        let rig = Rig()
        rig.sessions = [:]
        await rig.controller.receive(Self.notification(.waiting))
        #expect(rig.center.posted.isEmpty)
    }

    @Test func startingToViewAnUnreadSessionClearsItAndItsDeliveredNotification() async {
        let rig = Rig()
        await rig.controller.sessionsChanged(Self.session(status: .idle, unread: true))
        rig.viewing = [Self.id]
        await rig.controller.viewingChanged(Self.session(status: .idle, unread: true))
        #expect(rig.marked == [Self.id])
        #expect(rig.center.removed == [HostSession(host: .local, session: Self.id)])
    }

    @Test func stoppingEndsTheEventConsumerForGood() async {
        let rig = Rig()
        let ended = Mutex(false)
        let (events, continuation) = AsyncStream.makeStream(of: SessionNotification.self)
        continuation.onTermination = { _ in ended.withLock { $0 = true } }
        rig.follow(events)
        #expect(rig.controller.isFollowingEvents)
        continuation.yield(Self.notification(.waiting))
        #expect(await HostFixtures.eventually { rig.center.posted.count == 1 })
        rig.controller.stop()
        #expect(!rig.controller.isFollowingEvents)
        // The iterator was cancelled: the stream terminated (no consumer left parked on it).
        #expect(await HostFixtures.eventually { ended.withLock { $0 } })
        // Never a second iterator, not even after stop.
        rig.follow(AsyncStream { _ in })
        #expect(!rig.controller.isFollowingEvents)
    }

    @Test func aSecondFollowIsIgnored() async {
        let rig = Rig()
        let (first, firstContinuation) = AsyncStream.makeStream(of: SessionNotification.self)
        let (second, secondContinuation) = AsyncStream.makeStream(of: SessionNotification.self)
        rig.follow(first)
        rig.follow(second)
        secondContinuation.yield(Self.notification(.stopped))
        firstContinuation.yield(Self.notification(.finished))
        #expect(await HostFixtures.eventually { rig.center.posted.count == 1 })
        #expect(rig.center.posted.map(\.body) == ["Finished."])
        rig.controller.stop()
    }

    // MARK: Removed sessions (#242)

    static let otherID = SessionID(host: host, local: "s2")

    /// `session(...)` plus a second, still-present session.
    static func twoSessions(status: SessionStatus = .idle, unread: Bool = false) -> [SessionID: Session] {
        var sessions = session(status: status, unread: unread)
        sessions[otherID] = Session(
            id: otherID, projectID: ProjectID(host: host, local: "q"), name: "other", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        return sessions
    }

    @Test(arguments: [SessionNotification.Kind.waiting, .finished])
    func aRemovedSessionsDeliveredNotificationsGoAndOthersStay(kind: SessionNotification.Kind) async {
        let rig = Rig()
        await rig.controller.sessionsChanged(Self.twoSessions(status: .running))
        await rig.controller.receive(Self.notification(kind))
        #expect(rig.center.posted.map(\.sessionID) == [Self.id])
        await rig.controller.sessionsChanged(Self.twoSessions(status: .waiting, unread: true))
        #expect(rig.center.removed.isEmpty)
        // Its project is removed: the session leaves the store, the other one stays.
        var remaining = Self.twoSessions(status: .waiting, unread: true)
        remaining[Self.id] = nil
        await rig.controller.sessionsChanged(remaining)
        #expect(rig.center.removed == [HostSession(host: .local, session: Self.id)])
        await rig.controller.sessionsChanged(remaining)
        #expect(rig.center.removed == [HostSession(host: .local, session: Self.id)])
    }

    @Test func aReconnectPurgesOnlySessionsTheWelcomeLacks() async {
        let rig = Rig()
        await rig.controller.sessionsChanged(Self.twoSessions(status: .waiting))
        // A Welcome with the same sessions removes nothing (a disconnect itself never reaches the controller).
        await rig.controller.sessionsChanged(Self.twoSessions(status: .waiting))
        #expect(rig.center.removed.isEmpty)
        // The project went while disconnected: the next Welcome lacks its session.
        var remaining = Self.twoSessions(status: .waiting)
        remaining[Self.id] = nil
        await rig.controller.sessionsChanged(remaining)
        #expect(rig.center.removed == [HostSession(host: .local, session: Self.id)])
    }

    @Test func aVanishedSessionsApprovalIsRemovedOnce() async {
        let rig = Rig()
        rig.sessions = Self.approval("r1")
        await rig.controller.sessionsChanged(Self.approval("r1"))
        await rig.controller.receive(Self.approvalNotification("r1"))
        await rig.controller.sessionsChanged([:])
        #expect(rig.center.removed == [HostSession(host: .local, session: Self.id)])
    }

    @Test func contentForEachKindIsLocalizedAndNamesTheSession() {
        let id = Self.id
        let waiting = NotificationContent.make(from: Self.notification(.waiting), host: .local, hostName: nil)
        let stopped = NotificationContent.make(
            from: SessionNotification(sessionID: id, kind: .stopped, sessionName: "main", projectName: "demo", detail: "boom"),
            host: .local, hostName: nil
        )
        #expect(waiting.title == "demo · main")
        #expect(!waiting.body.isEmpty)
        #expect(stopped.body == "boom")
    }

    // MARK: Hosts (#158)

    static let studio = HostRef.remote("h-studio")

    static func notification(_ kind: SessionNotification.Kind) -> SessionNotification {
        SessionNotification(sessionID: id, kind: kind, sessionName: "main", projectName: "demo", detail: nil)
    }

    @Test func aReportedOutcomeShowsItsSummaryUnderTheState() {
        func body(_ kind: SessionNotification.Kind, _ summary: String?) -> String {
            let note = SessionNotification(sessionID: Self.id, kind: kind, sessionName: "main", projectName: "demo", detail: nil, body: summary)
            return NotificationContent.make(from: note, host: .local, hostName: nil).body
        }
        #expect(body(.reportedDone, "All green") == "Done: All green")
        #expect(body(.reportedBlocked, "Needs the key") == "Blocked: Needs the key")
        #expect(body(.reportedFailed, "Tests red") == "Failed: Tests red")
        #expect(body(.reportedDone, nil) == "Done.")
        #expect(body(.reportedBlocked, "  ") == "Blocked.")
        #expect(body(.reportedFailed, nil) == "Failed.")
        // #1120: a hand-off names the person's next step.
        #expect(body(.reportedHandoff, "Run /ptr:done") == "Your turn: Run /ptr:done")
        #expect(body(.reportedHandoff, nil) == "Your turn.")
    }

    @Test func aReportedOutcomeReplacesTheTurnsEarlierNotification() async throws {
        let rig = Rig()
        let note = SessionNotification(sessionID: Self.id, kind: .reportedDone, sessionName: "main", projectName: "demo", detail: nil, body: "ok")
        await rig.controller.receive(note)
        #expect(rig.center.posted.map(\.identifier) == [NotificationContent.identifier(host: .local, session: Self.id)])
    }

    @Test func aLimitNotificationNamesTheKindAndTheResetTime() {
        let reset = Date(timeIntervalSince1970: 1_000_000)
        let time = LimitBannerModel.absolute(reset, now: .now, locale: .autoupdatingCurrent, timeZone: .autoupdatingCurrent)
        func body(_ kind: AgentLimit.Kind?, _ resetsAt: Date?) -> String {
            let note = SessionNotification(
                sessionID: Self.id, kind: .limitReached, sessionName: "main", projectName: "demo", detail: nil,
                resetsAt: resetsAt, limitKind: kind)
            return NotificationContent.make(from: note, host: .local, hostName: nil).body
        }
        #expect(body(.session, reset) == "Session limit reached. Resets at \(time).")
        #expect(body(.weekly, reset) == "Weekly limit reached. Resets at \(time).")
        #expect(body(.session, nil) == "Session limit reached.")
        #expect(body(.weekly, nil) == "Weekly limit reached.")
        // The banner's wording for a limit of no known kind.
        #expect(body(.other, nil) == "Usage limit reached.")
        #expect(body(nil, nil) == "Usage limit reached.")
        let resetNote = NotificationContent.make(from: Self.notification(.limitReset), host: .local, hostName: nil)
        #expect(resetNote.body == "Limit reset. You can continue.")
    }

    @Test func aResetOnAnotherDayNamesTheWeekday() {
        // Sunday 2026-10-25 12:50 UTC.
        let now = Date(timeIntervalSince1970: 1_792_932_600)
        func body(_ resetsAt: Date) -> String {
            NotificationContent.limitBody(
                kind: .weekly, resetsAt: resetsAt, now: now, locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!
            ).replacing("\u{202F}", with: " ")
        }
        #expect(body(now.addingTimeInterval(2 * 3600 + 10 * 60)) == "Weekly limit reached. Resets at 3:00 PM.")
        #expect(body(now.addingTimeInterval(3 * 86400 + 2 * 3600 + 10 * 60)) == "Weekly limit reached. Resets at Wed 3:00 PM.")
    }

    @Test func aRemoteHostsNotificationNamesTheHostAndThisMacsDoesNot() {
        let local = NotificationContent.make(from: Self.notification(.waiting), host: .local, hostName: nil)
        let remote = NotificationContent.make(from: Self.notification(.waiting), host: Self.studio, hostName: "Studio")
        #expect(local.title == "demo · main")
        #expect(remote.title == "Studio · demo · main")
        #expect(remote.body == local.body)
        #expect(local.host == .local)
        #expect(remote.host == Self.studio)
        #expect(remote.hostName == "Studio")
    }

    @Test func theSameSessionIDOnTwoHostsGetsTwoIdentifiers() {
        // HostIDs are derived from host names and not unique across Macs: two hosts can report the same SessionID.
        let local = NotificationContent.make(from: Self.notification(.waiting), host: .local, hostName: nil)
        let remote = NotificationContent.make(from: Self.notification(.waiting), host: Self.studio, hostName: "Studio")
        #expect(local.sessionID == remote.sessionID)
        #expect(local.identifier != remote.identifier)
        #expect(local.identifier == "local|h:s")
        #expect(remote.identifier == "remote:h-studio|h:s")
        // Never a pairing's identifier.
        #expect(!local.identifier.hasPrefix("pairing-"))
    }

    @Test func thisMacAlsoOwnsThePreUpgradeBareIdentifierAndARemoteDoesNot() {
        // Removed when read, and replaced when This Mac posts again (no duplicate next to an old-format one).
        #expect(NotificationContent.deliveredIdentifiers(host: .local, session: Self.id) == ["local|h:s", "h:s"])
        #expect(NotificationContent.deliveredIdentifiers(host: Self.studio, session: Self.id) == ["remote:h-studio|h:s"])
    }

    @Test func aHostsIdentifiersAreTellableFromEveryOthers() {
        #expect(NotificationContent.isIdentifier("remote:h-studio|h:s", of: Self.studio))
        #expect(!NotificationContent.isIdentifier("remote:h-studio2|h:s", of: Self.studio))
        #expect(!NotificationContent.isIdentifier("local|h:s", of: Self.studio))
        #expect(!NotificationContent.isIdentifier("h:s", of: Self.studio))
        #expect(!NotificationContent.isIdentifier("pairing-p1", of: Self.studio))
    }

    @Test func aClickRoundTripsTheHostAndSession() {
        let remote = NotificationContent.make(from: Self.notification(.waiting), host: Self.studio, hostName: "Studio")
        #expect(NotificationClick(userInfo: remote.userInfo) == .session(HostSession(host: Self.studio, session: Self.id)))
        let local = NotificationContent.make(from: Self.notification(.finished), host: .local, hostName: nil)
        #expect(NotificationClick(userInfo: local.userInfo) == .session(HostSession(host: .local, session: Self.id)))
    }

    @Test func aNotificationFromAnOlderBuildWithoutAHostIsThisMacs() {
        #expect(NotificationClick(userInfo: ["session": "h:s"]) == .session(HostSession(host: .local, session: Self.id)))
        #expect(
            NotificationClick(userInfo: ["session": "h:s", "host": "garbled"])
                == .session(HostSession(host: .local, session: Self.id))
        )
        #expect(NotificationClick(userInfo: ["session": "h:s", "host": 7]) == .session(HostSession(host: .local, session: Self.id)))
    }

    @Test func aPairingClickIsNeverASessionClick() {
        let pairing = PairingNotificationContent.make(from: PairingInfo(id: "p1", code: "123456", deviceName: "Phone", expiresAt: .distantFuture))
        #expect(NotificationClick(userInfo: pairing.userInfo) == .pairing("p1"))
        // Even with a session key next to it.
        #expect(NotificationClick(userInfo: ["pairing": "p1", "session": "h:s"]) == .pairing("p1"))
    }

    @Test func aClickWithoutASessionOrPairingIsIgnored() {
        #expect(NotificationClick(userInfo: [:]) == nil)
        #expect(NotificationClick(userInfo: ["session": "not an id"]) == nil)
        #expect(NotificationClick(userInfo: ["host": "local"]) == nil)
    }

    @Test func aRemoteControllerPostsWithItsHostAndReadsWithIt() async {
        let rig = Rig(host: Self.studio, hostName: "Studio")
        await rig.controller.receive(Self.notification(.waiting))
        #expect(rig.center.posted.map(\.host) == [Self.studio])
        #expect(rig.center.posted.first?.title == "Studio · demo · main")
        rig.viewing = [Self.id]
        await rig.controller.viewingChanged(Self.session(status: .waiting))
        #expect(rig.center.removed == [HostSession(host: Self.studio, session: Self.id)])
    }

    @Test func aRenamedHostIsNamedByItsCurrentName() async {
        let rig = Rig(host: Self.studio, hostName: "Studio")
        rig.hostName = "Attic"
        await rig.controller.receive(Self.notification(.waiting))
        #expect(rig.center.posted.first?.title == "Attic · demo · main")
    }

    // MARK: Approvals (#195)

    static let agentID = AgentID(host: host, local: "a")

    static func waitingSession(_ pending: PendingRequestSummary?) -> [SessionID: Session] {
        var sessions = session(status: .waiting)
        var agent = Agent(id: agentID, conversationID: nil, previousConversationIDs: [])
        agent.pendingRequest = pending
        sessions[id]?.agents = [agent]
        return sessions
    }

    /// A waiting push for approval `request` (`Bash · touch x`), as `DaemonStore` maps it.
    static func approvalNotification(_ request: String, detail: String? = "touch x") -> SessionNotification {
        SessionNotification(
            sessionID: id, kind: .waiting, sessionName: "main", projectName: "demo", detail: detail,
            approval: ApprovalRef(agent: agentID, request: request), tool: "Bash")
    }

    @Test func aWaitOnAnApprovalPostsWithTheRequestTheCategoryAndTheToolInTheBody() async throws {
        let rig = Rig()
        await rig.controller.receive(Self.approvalNotification("r1"))
        let posted = try #require(rig.center.posted.first)
        #expect(posted.approval == ApprovalRef(agent: Self.agentID, request: "r1"))
        #expect(posted.categoryIdentifier == "approval")
        #expect(posted.body.contains("Bash"))
        #expect(posted.body.contains("touch x"))
        #expect(posted.userInfo["agent"] == "h:a")
        #expect(posted.userInfo["request"] == "r1")
        #expect(posted.userInfo["session"] == "h:s")
    }

    @Test func aWaitOnAQuestionPostsWithoutActions() async throws {
        let rig = Rig()
        await rig.controller.receive(Self.notification(.waiting))
        let posted = try #require(rig.center.posted.first)
        #expect(posted.approval == nil)
        #expect(posted.categoryIdentifier == nil)
        #expect(posted.userInfo["agent"] == nil)
        #expect(posted.userInfo["request"] == nil)
    }

    @Test func anApprovalWithoutDetailNamesJustTheTool() {
        let note = SessionNotification(
            sessionID: Self.id, kind: .waiting, sessionName: "main", projectName: "demo", detail: nil,
            approval: ApprovalRef(agent: Self.agentID, request: "r1"), tool: "Edit")
        let content = NotificationContent.make(from: note, host: .local, hostName: nil)
        #expect(content.body.contains("Edit"))
        #expect(content.approval != nil)
    }

    @Test func allowAndDenyOnAPostedEventReachTheResponder() async throws {
        let rig = Rig(host: Self.studio, hostName: "Studio")
        rig.sessions = Self.approval("r1")
        await rig.controller.receive(Self.approvalNotification("r1"))
        let posted = try #require(rig.center.posted.first)
        let answerer = FakeAnswerer()
        answerer.modelsPending = true
        answerer.current = "r1"
        let responder = ApprovalResponder(resolve: { $0 == Self.studio ? answerer : nil }, center: rig.center)
        for (action, allow) in [("approval.deny", false), ("approval.allow", true)] {
            guard case .respond(let host, let session, _, let request, let decided)? =
                NotificationAction(userInfo: posted.userInfo, actionIdentifier: action) else {
                Issue.record("no respond action for \(action)")
                return
            }
            #expect(decided == allow)
            await responder.respond(host: host, session: session, request: request, allow: decided)
        }
        // The first tap answered it (deny); the second found it answered.
        #expect(answerer.answers.map(\.2) == [.deny(message: nil)])
        #expect(rig.center.removed == [HostSession(host: Self.studio, session: Self.id), HostSession(host: Self.studio, session: Self.id)])
    }

    private static func info(_ extra: [String: String] = [:]) -> [AnyHashable: Any] {
        var info: [String: String] = ["host": "remote:h-studio", "session": "h:s", "agent": "h:a", "request": "r1"]
        for (key, value) in extra { info[key] = value }
        return info
    }

    @Test func actionsMapToRespondAndTapToOpen() {
        let respond = { (allow: Bool) in
            NotificationAction.respond(host: Self.studio, session: Self.id, agent: Self.agentID, request: "r1", allow: allow)
        }
        #expect(NotificationAction(userInfo: Self.info(), actionIdentifier: "approval.allow") == respond(true))
        #expect(NotificationAction(userInfo: Self.info(), actionIdentifier: "approval.deny") == respond(false))
        #expect(
            NotificationAction(userInfo: Self.info(), actionIdentifier: UNNotificationDefaultActionIdentifier)
                == .open(.session(HostSession(host: Self.studio, session: Self.id))))
    }

    @Test func dismissUnknownAndIncompleteActionsMapToNothing() {
        #expect(NotificationAction(userInfo: Self.info(), actionIdentifier: UNNotificationDismissActionIdentifier) == nil)
        #expect(NotificationAction(userInfo: Self.info(), actionIdentifier: "approval.maybe") == nil)
        #expect(NotificationAction(userInfo: ["host": "local", "session": "h:s", "agent": "h:a"], actionIdentifier: "approval.allow") == nil)
        #expect(NotificationAction(userInfo: ["host": "local", "session": "h:s", "request": "r1"], actionIdentifier: "approval.allow") == nil)
        #expect(NotificationAction(userInfo: ["agent": "h:a", "request": "r1"], actionIdentifier: "approval.deny") == nil)
        #expect(NotificationAction(userInfo: Self.info(["agent": "garbled"]), actionIdentifier: "approval.deny") == nil)
        #expect(NotificationAction(userInfo: [:], actionIdentifier: UNNotificationDefaultActionIdentifier) == nil)
    }

    @MainActor final class FakeAnswerer: ApprovalAnswering {
        var answers: [(SessionID, String, PermissionDecision)] = []
        var failure: (any Error)?
        /// The session's current pending request, as the store would report it; answering the current one clears it.
        var current: String?
        /// Models `DaemonStore`: sends (records) only while `requestID` is the current one.
        var modelsPending = false
        /// Not loaded (no snapshot yet): answers `.notLoaded` and sends nothing.
        var loaded = true
        /// Whether `waitUntilLoaded` sees the store load within its timeout (it then becomes loaded).
        var loadsWhileWaiting = false
        var waits: [Duration] = []
        func respondToPending(session: SessionID, requestID: String, decision: PermissionDecision) async throws -> PendingResponse {
            guard loaded else { return .notLoaded }
            if modelsPending {
                guard current == requestID else { return .stale }
                answers.append((session, requestID, decision))
                if let failure { throw failure }
                current = nil
                return .sent
            }
            answers.append((session, requestID, decision))
            if let failure { throw failure }
            return .sent
        }
        func replyToPending(session: SessionID, requestID: String, text: String) async throws -> PendingResponse { .stale }
        func answerPersonApproval(_ id: String, allow: Bool) async throws {}
        func currentRequestID(session: SessionID) -> String? { current }
        func waitUntilLoaded(timeout: Duration) async -> Bool {
            waits.append(timeout)
            if loadsWhileWaiting { loaded = true }
            return loaded
        }
    }

    @Test func aStoreThatNeverLoadsKeepsTheNotification() async {
        let center = FakeCenter()
        let answerer = FakeAnswerer()
        answerer.modelsPending = true
        answerer.current = "A"
        answerer.loaded = false
        let responder = ApprovalResponder(resolve: { _ in answerer }, center: center, loadTimeout: .seconds(3))
        await responder.respond(host: .local, session: Self.id, request: "A", allow: true)
        #expect(answerer.waits == [.seconds(3)])
        #expect(answerer.answers.isEmpty)
        #expect(center.removed.isEmpty)
    }

    @Test func aStoreThatLoadsWithinTheTimeoutIsAnsweredOnTheRetry() async {
        let center = FakeCenter()
        let answerer = FakeAnswerer()
        answerer.modelsPending = true
        answerer.current = "A"
        answerer.loaded = false
        answerer.loadsWhileWaiting = true
        let responder = ApprovalResponder(resolve: { _ in answerer }, center: center)
        await responder.respond(host: .local, session: Self.id, request: "A", allow: false)
        #expect(answerer.waits.count == 1)
        #expect(answerer.answers.count == 1)
        #expect(answerer.answers.first?.2 == .deny(message: nil))
        #expect(center.removed == [Self.sessionKey])
    }

    @Test func aStaleAnswerWithNothingPendingRemovesTheNotification() async {
        let center = FakeCenter()
        let answerer = FakeAnswerer()
        answerer.modelsPending = true
        answerer.current = nil
        let responder = ApprovalResponder(resolve: { _ in answerer }, center: center)
        await responder.respond(host: .local, session: Self.id, request: "A", allow: true)
        #expect(answerer.answers.isEmpty)
        #expect(answerer.waits.isEmpty)
        #expect(center.removed == [Self.sessionKey])
    }

    @Test func respondingAnswersOnTheRightHostAndRemovesTheDeliveredNotification() async {
        let center = FakeCenter()
        let local = FakeAnswerer()
        let studio = FakeAnswerer()
        let responder = ApprovalResponder(resolve: { $0 == .local ? local : (($0 == Self.studio) ? studio : nil) }, center: center)
        await responder.respond(host: Self.studio, session: Self.id, request: "r1", allow: true)
        #expect(local.answers.isEmpty)
        #expect(studio.answers.count == 1)
        #expect(studio.answers.first?.0 == Self.id)
        #expect(studio.answers.first?.1 == "r1")
        #expect(studio.answers.first?.2 == .allow)
        #expect(center.removed == [HostSession(host: Self.studio, session: Self.id)])
        await responder.respond(host: .local, session: Self.id, request: "r2", allow: false)
        #expect(local.answers.first?.2 == .deny(message: nil))
    }

    @Test func respondingForAnUnknownHostDoesNothing() async {
        let center = FakeCenter()
        let responder = ApprovalResponder(resolve: { _ in nil }, center: center)
        await responder.respond(host: Self.studio, session: Self.id, request: "r1", allow: true)
        #expect(center.removed.isEmpty)
    }

    @Test func aFailedAnswerIsSwallowedAndKeepsTheNotification() async {
        struct Boom: Error {}
        let center = FakeCenter()
        let answerer = FakeAnswerer()
        answerer.failure = Boom()
        let responder = ApprovalResponder(resolve: { _ in answerer }, center: center)
        await responder.respond(host: .local, session: Self.id, request: "r1", allow: true)
        #expect(answerer.answers.count == 1)
        #expect(center.removed.isEmpty)
    }

    // MARK: Stale approval notifications

    static func approval(_ id: String) -> [SessionID: Session] {
        waitingSession(PendingRequestSummary(requestID: id, kind: .approval, tool: "Bash"))
    }

    private static let sessionKey = HostSession(host: .local, session: id)

    /// A rig whose delivered notification is the Allow / Deny for `request`.
    private static func delivered(_ request: String) async -> Rig {
        let rig = Rig()
        rig.sessions = approval(request)
        await rig.controller.sessionsChanged(approval(request))
        await rig.controller.receive(approvalNotification(request))
        return rig
    }

    @Test func anApprovalAnsweredElsewhereRemovesItsDeliveredNotificationOnce() async {
        let rig = await Self.delivered("r1")
        #expect(rig.center.removed.isEmpty)
        await rig.controller.sessionsChanged(Self.session(status: .idle))
        await rig.controller.sessionsChanged(Self.session(status: .idle))
        #expect(rig.center.removed == [Self.sessionKey])
    }

    /// #438: a question's Reply notification goes too once the question is answered elsewhere, not at the next connect.
    @Test func aQuestionAnsweredElsewhereRemovesItsDeliveredNotification() async {
        let rig = Rig()
        let question = Self.waitingSession(PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion"))
        rig.sessions = question
        await rig.controller.sessionsChanged(question)
        await rig.controller.receive(SessionNotification(
            sessionID: Self.id, kind: .waiting, sessionName: "main", projectName: "demo", detail: "Which?",
            question: ApprovalRef(agent: Self.agentID, request: "q1")))
        await rig.controller.sessionsChanged(question)
        #expect(rig.center.removed.isEmpty, "still pending")
        await rig.controller.sessionsChanged(Self.session(status: .running))
        #expect(rig.center.removed == [Self.sessionKey])
    }

    @Test func aWaitingSessionWhoseApprovalWasAnsweredRemovesItToo() async {
        let rig = await Self.delivered("r1")
        await rig.controller.sessionsChanged(Self.waitingSession(nil))
        #expect(rig.center.removed == [Self.sessionKey])
    }

    @Test func aReplacingApprovalPushedFirstPostsTheNewOneAndRemovesNothing() async {
        let rig = await Self.delivered("A")
        rig.sessions = Self.approval("B")
        await rig.controller.receive(Self.approvalNotification("B"))
        await rig.controller.sessionsChanged(Self.approval("B"))
        #expect(rig.center.posted.map { $0.approval?.request } == ["A", "B"])
        #expect(rig.center.removed.isEmpty)
    }

    @Test func aReplacingApprovalSeenBeforeItsPushRemovesTheOldOneThenPostsTheNew() async {
        let rig = await Self.delivered("A")
        // The upsert overtakes the push: A's actions are gone at once, B's notification follows.
        await rig.controller.sessionsChanged(Self.approval("B"))
        #expect(rig.center.removed == [Self.sessionKey])
        rig.sessions = Self.approval("B")
        await rig.controller.receive(Self.approvalNotification("B"))
        await rig.controller.sessionsChanged(Self.approval("B"))
        #expect(rig.center.posted.map { $0.approval?.request } == ["A", "B"])
        #expect(rig.center.removed == [Self.sessionKey])
    }

    @Test func anApprovalPushThatOvertakesItsUpsertIsKeptUntilTheMirrorShowedItAndThenStopsShowingIt() async {
        let rig = Rig()
        // The push lands first: the mirror still shows the session running, without request R.
        rig.sessions = Self.session(status: .running)
        await rig.controller.receive(Self.approvalNotification("R"))
        #expect(rig.center.posted.count == 1)
        // Another change (or an earlier pending upsert) reads a mirror that doesn't show R yet: not an answer.
        await rig.controller.sessionsChanged(Self.session(status: .running))
        #expect(rig.center.removed.isEmpty)
        // R's upsert arrives, then R is answered elsewhere: removed once.
        await rig.controller.sessionsChanged(Self.approval("R"))
        #expect(rig.center.removed.isEmpty)
        await rig.controller.sessionsChanged(Self.session(status: .idle))
        await rig.controller.sessionsChanged(Self.session(status: .idle))
        #expect(rig.center.removed == [Self.sessionKey])
    }

    @Test func anUnchangedWaitRemovesNothing() async {
        let rig = await Self.delivered("r1")
        await rig.controller.sessionsChanged(Self.approval("r1"))
        await rig.controller.sessionsChanged(Self.approval("r1"))
        #expect(rig.center.removed.isEmpty)
    }

    @Test func aQuestionWaitNeverRemovesAnything() async {
        let rig = Rig()
        let question = Self.waitingSession(PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion"))
        rig.sessions = question
        await rig.controller.sessionsChanged(question)
        await rig.controller.receive(Self.notification(.waiting))
        await rig.controller.sessionsChanged(Self.session(status: .idle))
        #expect(rig.center.removed.isEmpty)
    }

    @Test func aLaterNotificationReplacingAnApprovalLeavesNothingToRemove() async {
        let rig = await Self.delivered("r1")
        // The session stopped: its notification replaces the approval's (same identifier), no actions any more.
        await rig.controller.receive(Self.notification(.stopped))
        await rig.controller.sessionsChanged(Self.session(status: .stopped))
        #expect(rig.center.removed.isEmpty)
    }

    @Test func theNullCenterIsUnaffectedByStaleRemoval() async {
        let controller = NotificationController(
            host: .local, hostName: { nil }, projects: { [Self.project] }, sessions: { Self.approval("r1") },
            viewing: { [] }, kinds: { Self.allKinds }, markSeen: { _ in })
        await controller.receive(Self.approvalNotification("r1"))
        await controller.sessionsChanged(Self.session(status: .idle))
    }

    @Test func aStaleTapWithANewerRequestPendingLeavesTheNewNotification() async {
        let center = FakeCenter()
        let answerer = FakeAnswerer()
        answerer.modelsPending = true
        answerer.current = "B"
        let responder = ApprovalResponder(resolve: { _ in answerer }, center: center)
        await responder.respond(host: .local, session: Self.id, request: "A", allow: true)
        #expect(answerer.answers.isEmpty)
        #expect(center.removed.isEmpty)
    }

    @Test func aMatchingOrGoneRequestRemovesTheNotification() async {
        let center = FakeCenter()
        let answerer = FakeAnswerer()
        answerer.modelsPending = true
        answerer.current = "A"
        let responder = ApprovalResponder(resolve: { _ in answerer }, center: center)
        await responder.respond(host: .local, session: Self.id, request: "A", allow: true)
        #expect(answerer.answers.count == 1)
        #expect(center.removed == [Self.sessionKey])
    }

    @Test func respondingTwiceForTheSameDeliverySendsOnce() async {
        let center = FakeCenter()
        let answerer = FakeAnswerer()
        answerer.modelsPending = true
        answerer.current = "A"
        let responder = ApprovalResponder(resolve: { _ in answerer }, center: center)
        await responder.respond(host: .local, session: Self.id, request: "A", allow: true)
        await responder.respond(host: .local, session: Self.id, request: "A", allow: false)
        #expect(answerer.answers.count == 1)
        #expect(answerer.answers.first?.2 == .allow)
    }

    // MARK: Long build/test job finished (#192)

    static let now = Date(timeIntervalSince1970: 1_000_000)

    static func slots(_ jobs: SlotJob...) -> SlotSnapshot { SlotSnapshot(revision: 1, pools: [], jobs: jobs) }

    /// Enqueued 15 minutes before `now`, admitted 5 minutes after that.
    static let longJob = SlotJob(
        id: "xcode:1", pool: "xcode", weight: 1, state: .running, project: "demo", worktree: "/w/main", sessionID: id,
        label: "test --ui", command: "xcodebuild test", enqueuedAt: now.addingTimeInterval(-900),
        admittedAt: now.addingTimeInterval(-600)
    )

    @Test func aLongJobThatFinishesPostsItsOwnNotification() async {
        let rig = Rig()
        await rig.controller.syncSlots(Self.slots(Self.longJob), isLive: true, now: Self.now)
        #expect(rig.center.posted.isEmpty)
        await rig.controller.syncSlots(Self.slots(), isLive: true, now: Self.now)
        #expect(rig.center.posted.count == 1)
        let notice = rig.center.posted.first
        #expect(notice?.sessionID == Self.id)
        #expect(notice?.title == "demo")
        #expect(notice?.body == "main · test --ui finished (waited 5m, ran 10m)")
        // Never replaces (or is replaced by) the session's turn notification.
        #expect(notice?.identifier == "local|h:s|slot")
        #expect(notice?.identifier != NotificationContent.identifier(host: .local, session: Self.id))
        #expect(notice.map { NotificationContent.isIdentifier($0.identifier, of: .local) } == true)
    }

    @Test func aShortJobOrAViewedSessionPostsNothing() async {
        let rig = Rig()
        var short = Self.longJob
        short.enqueuedAt = Self.now.addingTimeInterval(-300)
        await rig.controller.syncSlots(Self.slots(short), isLive: true, now: Self.now)
        await rig.controller.syncSlots(Self.slots(), isLive: true, now: Self.now)
        rig.viewing = [Self.id]
        await rig.controller.syncSlots(Self.slots(Self.longJob), isLive: true, now: Self.now)
        await rig.controller.syncSlots(Self.slots(), isLive: true, now: Self.now)
        #expect(rig.center.posted.isEmpty)
    }

    @Test func aQueueThatStopsBeingLiveIsBaselineNotEverythingFinished() async {
        let rig = Rig()
        await rig.controller.syncSlots(Self.slots(Self.longJob), isLive: true, now: Self.now)
        // Disconnected: the queue empties without being live.
        await rig.controller.syncSlots(.empty, isLive: false, now: Self.now)
        // Reconnected: the first live snapshot is a baseline again.
        await rig.controller.syncSlots(Self.slots(), isLive: true, now: Self.now)
        #expect(rig.center.posted.isEmpty)
    }

    @Test func aRemoteHostsSlotNoticeNamesTheHost() async {
        let rig = Rig(host: Self.studio, hostName: "Studio")
        await rig.controller.syncSlots(Self.slots(Self.longJob), isLive: true, now: Self.now)
        await rig.controller.syncSlots(Self.slots(), isLive: true, now: Self.now)
        #expect(rig.center.posted.first?.title == "Studio · demo")
        #expect(rig.center.posted.first?.identifier.hasSuffix("|slot") == true)
    }

    @Test func aSlotNoticeForASessionTheMirrorDoesntKnowIsSkipped() async {
        let rig = Rig()
        rig.sessions = [:]
        await rig.controller.syncSlots(Self.slots(Self.longJob), isLive: true, now: Self.now)
        await rig.controller.syncSlots(Self.slots(), isLive: true, now: Self.now)
        #expect(rig.center.posted.isEmpty)
    }

    @Test func observingAQueuePostsWhenALongJobFinishes() async throws {
        let rig = Rig()
        var job = Self.longJob
        // Real clock: the observed path stamps `now` itself.
        job.enqueuedAt = Date().addingTimeInterval(-900)
        job.admittedAt = Date().addingTimeInterval(-600)
        let source = FakeSlotSource(initial: Self.slots(job))
        let queue = SlotQueue(source: { source })
        rig.controller.observe(slots: queue)
        #expect(rig.controller.isObservingSlots)
        queue.start()
        #expect(await HostFixtures.eventually { queue.isLive })
        source.push(SlotSnapshot(revision: 2, pools: [], jobs: []))
        #expect(await HostFixtures.eventually { !rig.center.posted.isEmpty })
        #expect(rig.center.posted.first?.identifier == "local|h:s|slot")
        rig.controller.stop()
        #expect(!rig.controller.isObservingSlots)
        await queue.stop()
    }

    @Test func aSlotPostKeepsTheTurnNotificationAndReadingRemovesBoth() {
        let turn = NotificationContent(host: .local, hostName: nil, sessionID: Self.id, title: "t", body: "b")
        let slot = NotificationContent(host: .local, hostName: nil, sessionID: Self.id, title: "t", body: "b", form: .slot)
        #expect(slot.staleIdentifiers.isEmpty)
        // A turn notification still replaces This Mac's pre-upgrade bare form, never the slot notice.
        #expect(turn.staleIdentifiers == ["h:s"])
        let read = NotificationContent.readIdentifiers(host: .local, session: Self.id)
        #expect(read.contains(turn.identifier))
        #expect(read.contains(slot.identifier))
    }

    // MARK: Browser site approval notifications (#321)

    static func siteApproval(site: String? = "example.com") -> SessionNotification {
        SessionNotification(
            sessionID: id, kind: .browserApproval, sessionName: "main", projectName: "demo", detail: nil, title: site)
    }

    @Test func aSiteApprovalAsksToAllowTheSiteAndNamesSessionAndProject() {
        let content = NotificationContent.make(from: Self.siteApproval(), host: .local, hostName: nil)
        #expect(content.title == "Allow example.com?")
        #expect(content.body == "main · demo")
        #expect(content.approval == nil)
        #expect(content.categoryIdentifier == nil)
        let remote = NotificationContent.make(from: Self.siteApproval(), host: Self.studio, hostName: "Studio")
        #expect(remote.title == "Studio · Allow example.com?")
        #expect(remote.body == "Studio · main · demo")
    }

    @Test func aSiteApprovalHasItsOwnIdentifierAndIsRemovedWhenTheSessionIsRead() {
        let turn = NotificationContent.make(from: Self.notification(.finished), host: .local, hostName: nil)
        let site = NotificationContent.make(from: Self.siteApproval(), host: .local, hostName: nil)
        #expect(site.identifier == "local|h:s|site")
        #expect(site.identifier != turn.identifier)
        #expect(site.staleIdentifiers.isEmpty)
        #expect(!turn.staleIdentifiers.contains(site.identifier))
        #expect(NotificationContent.readIdentifiers(host: .local, session: Self.id).contains(site.identifier))
    }

    @Test func aSiteApprovalIsPostedAndLeavesADeliveredApprovalAlone() async {
        let rig = Rig()
        await rig.controller.receive(Self.siteApproval())
        #expect(rig.center.posted.map(\.title) == ["Allow example.com?"])
    }

    @Test func aViewedSessionGetsNoSiteBanner() async {
        let rig = Rig()
        rig.viewing = [Self.id]
        await rig.controller.receive(Self.siteApproval())
        #expect(rig.center.posted.isEmpty)
    }

    @Test func theSiteBannerIsRetractedOnceTheSessionHasNoPendingApproval() async {
        let rig = Rig()
        rig.siteSessions = [Self.id]
        await rig.controller.receive(Self.siteApproval())
        rig.controller.sitesChanged([Self.id])
        #expect(rig.center.removedIdentifiers.isEmpty)
        rig.controller.sitesChanged([])
        #expect(rig.center.removedIdentifiers == [["local|h:s|site"]])
        // Once: a later empty snapshot has nothing left to retract.
        rig.controller.sitesChanged([])
        #expect(rig.center.removedIdentifiers.count == 1)
    }

    @Test func aBannerWhoseRequestTheMirrorNeverShowedStays() async {
        let rig = Rig()
        await rig.controller.receive(Self.siteApproval())
        rig.controller.sitesChanged([])
        #expect(rig.center.removedIdentifiers.isEmpty)
        rig.controller.sitesChanged([Self.id])
        rig.controller.sitesChanged([])
        #expect(rig.center.removedIdentifiers == [["local|h:s|site"]])
    }

    @Test func aSecondPendingSiteKeepsTheBannerUntilBothAreGone() async {
        let rig = Rig()
        rig.siteSessions = [Self.id]
        await rig.controller.receive(Self.siteApproval())
        rig.controller.sitesChanged([Self.id])
        rig.controller.sitesChanged([Self.id])
        #expect(rig.center.removedIdentifiers.isEmpty)
    }

    // MARK: Terminal notifications (#194)

    static let terminalID = TerminalID(host: host, local: "t1")

    static func terminal(
        title: String?, body: String?, terminal: TerminalID? = terminalID, sessionName: String = "main"
    ) -> SessionNotification {
        SessionNotification(
            sessionID: id, kind: .terminal, sessionName: sessionName, projectName: "demo", detail: nil,
            terminalID: terminal, title: title, body: body
        )
    }

    @Test func aTerminalNotificationShowsItsTitleAndBody() {
        let content = NotificationContent.make(from: Self.terminal(title: "Build", body: "done"), host: .local, hostName: nil)
        #expect(content.title == "Build")
        #expect(content.body == "done")
        #expect(content.approval == nil)
        #expect(content.categoryIdentifier == nil)
        let remote = NotificationContent.make(from: Self.terminal(title: "Build", body: "done"), host: Self.studio, hostName: "Studio")
        #expect(remote.title == "Studio · Build")
    }

    @Test func aTerminalNotificationWithoutATitleIsTitledBySession() {
        let content = NotificationContent.make(from: Self.terminal(title: nil, body: "done"), host: .local, hostName: nil)
        #expect(content.title == "main")
        #expect(content.body == "done")
        // A blank title is no title.
        let blank = NotificationContent.make(from: Self.terminal(title: "  ", body: "done"), host: .local, hostName: nil)
        #expect(blank.title == "main")
    }

    @Test func aTerminalNotificationWithNeitherTitleNorSessionNameSaysTerminal() {
        // The session is unknown to the mapping (no name): never a blank title, never a crash.
        let content = NotificationContent.make(
            from: Self.terminal(title: nil, body: "done", terminal: nil, sessionName: ""), host: .local, hostName: nil
        )
        #expect(content.title == "Terminal")
        #expect(content.body == "done")
        #expect(content.identifier == "local|h:s|terminal|none")
        let titleOnly = NotificationContent.make(from: Self.terminal(title: "Ping", body: nil), host: .local, hostName: nil)
        #expect(titleOnly.title == "Ping")
        #expect(titleOnly.body.isEmpty)
    }

    @Test func aTerminalNotificationForASessionTheMirrorLacksIsNotPosted() async {
        let rig = Rig()
        rig.sessions = [:]
        await rig.controller.receive(Self.terminal(title: "Build", body: "done"))
        #expect(rig.center.posted.isEmpty)
    }

    @Test func terminalIdentifiersNeverReplaceTheTurnNotificationOrEachOther() {
        let turn = NotificationContent.make(from: Self.notification(.finished), host: .local, hostName: nil)
        let first = NotificationContent.make(from: Self.terminal(title: nil, body: "a"), host: .local, hostName: nil)
        let other = NotificationContent.make(
            from: Self.terminal(title: nil, body: "b", terminal: TerminalID(host: Self.host, local: "t2")), host: .local, hostName: nil
        )
        let unnamed = NotificationContent.make(from: Self.terminal(title: nil, body: "c", terminal: nil), host: .local, hostName: nil)
        let slot = NotificationContent(host: .local, hostName: nil, sessionID: Self.id, title: "t", body: "b", form: .slot)
        #expect(first.identifier == "local|h:s|terminal|h:t1")
        #expect(Set([turn, first, other, unnamed, slot].map(\.identifier)).count == 5)
        // The same terminal again replaces its own notification only.
        let again = NotificationContent.make(from: Self.terminal(title: nil, body: "z"), host: .local, hostName: nil)
        #expect(again.identifier == first.identifier)
        #expect(first.staleIdentifiers.isEmpty)
        #expect(!turn.staleIdentifiers.contains(first.identifier))
        // Another host's same session and terminal ids stay apart.
        let remote = NotificationContent.make(from: Self.terminal(title: nil, body: "a"), host: Self.studio, hostName: "Studio")
        #expect(remote.identifier != first.identifier)
        #expect(NotificationContent.isIdentifier(remote.identifier, of: Self.studio))
    }

    @Test func readingOrLosingTheSessionRemovesItsTerminalNotificationsOnly() {
        let first = NotificationContent.make(from: Self.terminal(title: nil, body: "a"), host: .local, hostName: nil)
        let unnamed = NotificationContent.make(from: Self.terminal(title: nil, body: "c", terminal: nil), host: .local, hostName: nil)
        let turn = NotificationContent.make(from: Self.notification(.finished), host: .local, hostName: nil)
        for identifier in [first.identifier, unnamed.identifier, turn.identifier, "h:s", "local|h:s|slot"] {
            #expect(NotificationContent.isRead(identifier, host: .local, session: Self.id))
        }
        // Another session (one whose id merely starts the same), another host, a pairing: kept.
        let otherSession = NotificationContent.make(
            from: SessionNotification(
                sessionID: SessionID(host: Self.host, local: "s2"), kind: .terminal, sessionName: "x", projectName: "",
                detail: nil, terminalID: Self.terminalID, body: "b"
            ), host: .local, hostName: nil
        )
        #expect(!NotificationContent.isRead(otherSession.identifier, host: .local, session: Self.id))
        #expect(!NotificationContent.isRead("remote:h-studio|h:s|terminal|h:t1", host: .local, session: Self.id))
        #expect(!NotificationContent.isRead("pairing-p1", host: .local, session: Self.id))
    }

    @Test func aTerminalPostKeepsTheDeliveredApprovalTracked() async {
        let rig = await Self.delivered("r1")
        // A terminal notification lands beside the approval: it neither replaces it nor forgets it.
        await rig.controller.receive(Self.terminal(title: nil, body: "ping"))
        #expect(rig.center.posted.count == 2)
        // The approval is answered elsewhere: its notification is removed (the terminal one stays).
        await rig.controller.sessionsChanged(Self.session(status: .idle))
        #expect(rig.center.removed == [Self.sessionKey])
    }

    @Test func aViewedSessionsTerminalNotificationIsNotPosted() async {
        let rig = Rig()
        rig.viewing = [Self.id]
        await rig.controller.receive(Self.terminal(title: "Build", body: "done"))
        #expect(rig.center.posted.isEmpty)
        rig.viewing = []
        await rig.controller.receive(Self.terminal(title: "Build", body: "done"))
        #expect(rig.center.posted.map(\.identifier) == ["local|h:s|terminal|h:t1"])
        // Clicking it opens the session.
        #expect(NotificationClick(userInfo: rig.center.posted[0].userInfo) == .session(HostSession(host: .local, session: Self.id)))
    }

    @Test func aGoneSessionsTerminalNotificationIsRemoved() async {
        let rig = Rig()
        await rig.controller.sessionsChanged(Self.session())
        await rig.controller.receive(Self.terminal(title: nil, body: "ping"))
        await rig.controller.sessionsChanged([:])
        let gone = HostSession(host: .local, session: Self.id)
        #expect(rig.center.removed == [gone])
        // The delivered list is scanned too (ids from an earlier process are not tracked).
        #expect(rig.center.scanned == [gone])
    }

    @Test func readingASessionRemovesExactlyItsTrackedTerminalIdentifiersWithoutScanning() async throws {
        let rig = Rig()
        let other = TerminalID(host: Self.host, local: "t2")
        await rig.controller.receive(Self.terminal(title: nil, body: "a"))
        await rig.controller.receive(Self.terminal(title: nil, body: "b", terminal: other))
        await rig.controller.receive(Self.terminal(title: nil, body: "c", terminal: nil))
        rig.viewing = [Self.id]
        await rig.controller.viewingChanged(Self.session())
        #expect(rig.center.removed == [Self.sessionKey])
        try #require(rig.center.removedIdentifiers.count == 1)
        #expect(Set(rig.center.removedIdentifiers[0]) == [
            "local|h:s|terminal|h:t1", "local|h:s|terminal|h:t2", "local|h:s|terminal|none",
        ])
        #expect(rig.center.scanned.isEmpty)
        // Tracking is cleared: reading again removes no terminal identifiers and still never scans.
        await rig.controller.viewingChanged(Self.session())
        #expect(rig.center.removedIdentifiers.count == 1)
        #expect(rig.center.scanned.isEmpty)
    }

    @Test func aTerminalPostedAgainIsTrackedOnce() async {
        let rig = Rig()
        await rig.controller.receive(Self.terminal(title: nil, body: "a"))
        await rig.controller.receive(Self.terminal(title: nil, body: "b"))
        rig.viewing = [Self.id]
        await rig.controller.viewingChanged(Self.session())
        #expect(rig.center.removedIdentifiers == [["local|h:s|terminal|h:t1"]])
    }

    @Test func readingOneSessionLeavesAnotherSessionsTerminalNotificationsTracked() async {
        let rig = Rig()
        let second = SessionID(host: Self.host, local: "s2")
        rig.sessions[second] = Session(
            id: second, projectID: Self.project.id, name: "other", workspace: .root, status: .idle, agents: [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        await rig.controller.receive(Self.terminal(title: nil, body: "a"))
        await rig.controller.receive(SessionNotification(
            sessionID: second, kind: .terminal, sessionName: "other", projectName: "demo", detail: nil,
            terminalID: Self.terminalID, body: "z"
        ))
        rig.viewing = [second]
        await rig.controller.viewingChanged(rig.sessions)
        #expect(rig.center.removedIdentifiers == [["local|h:s2|terminal|h:t1"]])
        rig.viewing = [Self.id]
        await rig.controller.viewingChanged(rig.sessions)
        #expect(rig.center.removedIdentifiers.last == ["local|h:s|terminal|h:t1"])
    }

    @Test func aReadWithNothingTrackedRemovesNoTerminalIdentifiers() async {
        let rig = Rig()
        rig.viewing = [Self.id]
        await rig.controller.viewingChanged(Self.session())
        #expect(rig.center.removed == [Self.sessionKey])
        #expect(rig.center.removedIdentifiers.isEmpty)
        #expect(rig.center.scanned.isEmpty)
    }

    @Test func aTerminalNotificationAlwaysNamesItsSourceInTheSubtitle() {
        let content = NotificationContent.make(from: Self.terminal(title: "Build", body: "done"), host: .local, hostName: nil)
        #expect(content.subtitle == "main · Terminal")
        let remote = NotificationContent.make(from: Self.terminal(title: "Build", body: "done"), host: Self.studio, hostName: "Studio")
        #expect(remote.subtitle == "Studio · main · Terminal")
        // A title posing as an agent notification still sits above the real source.
        let spoof = NotificationContent.make(from: Self.terminal(title: "demo · main", body: "Waiting for you."), host: .local, hostName: nil)
        #expect(spoof.title == "demo · main")
        #expect(spoof.subtitle == "main · Terminal")
        // No session name: the subtitle is still never empty.
        let unnamed = NotificationContent.make(from: Self.terminal(title: nil, body: "x", sessionName: ""), host: .local, hostName: nil)
        #expect(unnamed.title == "Terminal")
        #expect(unnamed.subtitle == "Terminal")
        // The other forms have none.
        #expect(NotificationContent.make(from: Self.notification(.finished), host: .local, hostName: nil).subtitle.isEmpty)
    }
}
