import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import UserNotifications
import Testing
@testable import Percolator_Dev

final class FakeCenter: NotificationPosting, Sendable {
    private struct State {
        var posted: [NotificationContent] = []
        var removed: [HostSession] = []
        var pairings: [PairingNotificationContent] = []
        var removedPairings: [String] = []
        var removedHosts: [HostRef] = []
        var authorizations = 0
    }

    private let state = Mutex(State())
    var posted: [NotificationContent] { state.withLock { $0.posted } }
    var removed: [HostSession] { state.withLock { $0.removed } }
    var authorizations: Int { state.withLock { $0.authorizations } }
    var pairings: [PairingNotificationContent] { state.withLock { $0.pairings } }
    var removedPairings: [String] { state.withLock { $0.removedPairings } }
    var removedHosts: [HostRef] { state.withLock { $0.removedHosts } }

    func requestAuthorization() async { state.withLock { $0.authorizations += 1 } }
    func post(_ content: NotificationContent) async { state.withLock { $0.posted.append(content) } }
    func removeDelivered(host: HostRef, session: SessionID) async {
        state.withLock { $0.removed.append(HostSession(host: host, session: session)) }
    }
    func removeAllDelivered(host: HostRef) async { state.withLock { $0.removedHosts.append(host) } }
    func postPairing(_ content: PairingNotificationContent) async { state.withLock { $0.pairings.append(content) } }
    func removePairing(id: String) async { state.withLock { $0.removedPairings.append(id) } }
}

@MainActor @Suite struct NotificationControllerTests {
    static let host = HostID(rawValue: "h")
    static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/", isGitRepository: false)
    static let id = SessionID(host: host, local: "s")

    static func session(status: SessionStatus = .idle, unread: Bool = false) -> [SessionID: Session] {
        [id: Session(
            id: id, projectID: project.id, name: "main", workspace: .root, status: status, agents: [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0), unread: unread
        )]
    }

    @MainActor final class Rig {
        let center: FakeCenter
        let host: HostRef
        var hostName: String?
        var viewing: Set<SessionID> = []
        var marked: [SessionID] = []
        lazy var controller = NotificationController(
            center: center, host: host, hostName: { [unowned self] in hostName },
            projects: { [NotificationControllerTests.project] }, viewing: { [unowned self] in viewing },
            markSeen: { [unowned self] in marked.append($0) }
        )

        init(center: FakeCenter = FakeCenter(), host: HostRef = .local, hostName: String? = nil) {
            self.center = center
            self.host = host
            self.hostName = hostName
        }
    }

    @Test func nothingIsPostedForTheBaselineAndAWaitingTransitionPostsOnce() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        #expect(rig.center.posted.isEmpty)
        await rig.controller.sync(Self.session(status: .waiting))
        await rig.controller.sync(Self.session(status: .waiting))
        #expect(rig.center.posted.count == 1)
        #expect(rig.center.posted[0].sessionID == Self.id)
        #expect(rig.center.posted[0].title.contains("main"))
    }

    @Test func aSessionBeingViewedIsNotPostedAndItsUnreadIsClearedInstead() async {
        let rig = Rig()
        rig.viewing = [Self.id]
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(Self.session(status: .idle, unread: true))
        #expect(rig.center.posted.isEmpty)
        #expect(rig.marked == [Self.id])
        #expect(rig.center.removed.contains(HostSession(host: .local, session: Self.id)))
    }

    @Test func aFinishedTurnInTheBackgroundPostsAndKeepsUnread() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(Self.session(status: .idle, unread: true))
        #expect(rig.center.posted.count == 1)
        #expect(rig.marked.isEmpty)
    }

    @Test func startingToViewAnUnreadSessionClearsItAndItsDeliveredNotification() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .idle, unread: true))
        rig.viewing = [Self.id]
        await rig.controller.viewingChanged(Self.session(status: .idle, unread: true))
        #expect(rig.marked == [Self.id])
        #expect(rig.center.removed == [HostSession(host: .local, session: Self.id)])
    }

    @Test func changesWhileDisconnectedAreBaselineNotNewsAfterReconnecting() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        rig.controller.resetBaseline()
        await rig.controller.sync(Self.session(status: .waiting, unread: true))
        #expect(rig.center.posted.isEmpty)
        await rig.controller.sync(Self.session(status: .stopped))
        #expect(rig.center.posted.count == 1)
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

    @Test(arguments: [SessionStatus.waiting, .idle])
    func aRemovedSessionsDeliveredNotificationsGoAndOthersStay(status: SessionStatus) async {
        let rig = Rig()
        await rig.controller.sync(Self.twoSessions(status: .running))
        // A waiting (or finished) notification is delivered for `id`.
        await rig.controller.sync(Self.twoSessions(status: status, unread: true))
        #expect(rig.center.posted.map(\.sessionID) == [Self.id])
        #expect(rig.center.removed.isEmpty)
        // Its project is removed: the session leaves the store, the other one stays.
        var remaining = Self.twoSessions(status: status, unread: true)
        remaining[Self.id] = nil
        await rig.controller.sync(remaining)
        #expect(rig.center.removed == [HostSession(host: .local, session: Self.id)])
        await rig.controller.sync(remaining)
        #expect(rig.center.removed == [HostSession(host: .local, session: Self.id)])
    }

    @Test func aDisconnectPurgesNothingAndAReconnectPurgesOnlySessionsTheWelcomeLacks() async {
        let rig = Rig()
        await rig.controller.sync(Self.twoSessions(status: .running))
        await rig.controller.sync(Self.twoSessions(status: .waiting))
        // A disconnect only resets the baseline (`observe` never syncs while not connected); a Welcome with the same
        // sessions removes nothing.
        rig.controller.resetBaseline()
        #expect(rig.center.removed.isEmpty)
        await rig.controller.sync(Self.twoSessions(status: .waiting))
        #expect(rig.center.removed.isEmpty)
        // The project went while disconnected: the next Welcome lacks its session.
        rig.controller.resetBaseline()
        var remaining = Self.twoSessions(status: .waiting)
        remaining[Self.id] = nil
        await rig.controller.sync(remaining)
        #expect(rig.center.removed == [HostSession(host: .local, session: Self.id)])
    }

    @Test func aVanishedSessionsApprovalIsRemovedOnce() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(Self.waitingSession(PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash")))
        await rig.controller.sync([:])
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
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(Self.session(status: .waiting))
        #expect(rig.center.posted.map(\.host) == [Self.studio])
        #expect(rig.center.posted.first?.title == "Studio · demo · main")
        rig.viewing = [Self.id]
        await rig.controller.viewingChanged(Self.session(status: .waiting))
        #expect(rig.center.removed == [HostSession(host: Self.studio, session: Self.id)])
    }

    @Test func aRenamedHostIsNamedByItsCurrentName() async {
        let rig = Rig(host: Self.studio, hostName: "Studio")
        await rig.controller.sync(Self.session(status: .running))
        rig.hostName = "Attic"
        await rig.controller.sync(Self.session(status: .waiting))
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

    @Test func aWaitOnAnApprovalPostsWithTheRequestTheCategoryAndTheToolInTheBody() async throws {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(Self.waitingSession(PendingRequestSummary(requestID: "r1", kind: .approval, tool: "Bash", detail: "touch x")))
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
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(Self.waitingSession(PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion")))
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

    @Test func anApprovalAnsweredElsewhereRemovesItsDeliveredNotificationOnce() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(Self.approval("r1"))
        #expect(rig.center.removed.isEmpty)
        await rig.controller.sync(Self.session(status: .idle))
        await rig.controller.sync(Self.session(status: .idle))
        #expect(rig.center.removed == [Self.sessionKey])
    }

    @Test func aWaitingSessionWhoseApprovalWasAnsweredRemovesItToo() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(Self.approval("r1"))
        await rig.controller.sync(Self.waitingSession(nil))
        #expect(rig.center.removed == [Self.sessionKey])
    }

    @Test func aReplacingApprovalPostsTheNewOneAndLeavesNoRemovalAfterIt() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(Self.approval("A"))
        await rig.controller.sync(Self.approval("B"))
        #expect(rig.center.posted.map { $0.approval?.request } == ["A", "B"])
        #expect(rig.center.removed.isEmpty)
    }

    @Test func anUnchangedWaitRemovesNothing() async {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(Self.approval("r1"))
        await rig.controller.sync(Self.approval("r1"))
        #expect(rig.center.removed.isEmpty)
    }

    @Test func aQuestionWaitNeverRemovesAnything() async {
        let rig = Rig()
        let question = Self.waitingSession(PendingRequestSummary(requestID: "q1", kind: .question, tool: "AskUserQuestion"))
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.sync(question)
        await rig.controller.sync(Self.session(status: .idle))
        #expect(rig.center.removed.isEmpty)
    }

    @Test func theNullCenterIsUnaffectedByStaleRemoval() async {
        let controller = NotificationController(
            host: .local, hostName: { nil }, projects: { [Self.project] }, viewing: { [] }, markSeen: { _ in })
        await controller.sync(Self.session(status: .running))
        await controller.sync(Self.approval("r1"))
        await controller.sync(Self.session(status: .idle))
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
        await rig.controller.sync(Self.session(status: .running))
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
        await rig.controller.sync(Self.session(status: .running))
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
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.syncSlots(Self.slots(Self.longJob), isLive: true, now: Self.now)
        // Disconnected: the queue empties without being live.
        await rig.controller.syncSlots(.empty, isLive: false, now: Self.now)
        // Reconnected: the first live snapshot is a baseline again.
        await rig.controller.syncSlots(Self.slots(), isLive: true, now: Self.now)
        #expect(rig.center.posted.isEmpty)
    }

    @Test func aRemoteHostsSlotNoticeNamesTheHost() async {
        let rig = Rig(host: Self.studio, hostName: "Studio")
        await rig.controller.sync(Self.session(status: .running))
        await rig.controller.syncSlots(Self.slots(Self.longJob), isLive: true, now: Self.now)
        await rig.controller.syncSlots(Self.slots(), isLive: true, now: Self.now)
        #expect(rig.center.posted.first?.title == "Studio · demo")
        #expect(rig.center.posted.first?.identifier.hasSuffix("|slot") == true)
    }

    @Test func aSlotNoticeForASessionTheMirrorDoesntKnowIsSkipped() async {
        let rig = Rig()
        // No sessions synced: the finished job's session is unknown.
        await rig.controller.syncSlots(Self.slots(Self.longJob), isLive: true, now: Self.now)
        await rig.controller.syncSlots(Self.slots(), isLive: true, now: Self.now)
        #expect(rig.center.posted.isEmpty)
    }

    @Test func observingAQueuePostsWhenALongJobFinishes() async throws {
        let rig = Rig()
        await rig.controller.sync(Self.session(status: .running))
        var job = Self.longJob
        // Real clock: the observed path stamps `now` itself.
        job.enqueuedAt = Date().addingTimeInterval(-900)
        job.admittedAt = Date().addingTimeInterval(-600)
        let source = FakeSlotSource(initial: Self.slots(job))
        let queue = SlotQueue(source: { source })
        rig.controller.observe(slots: queue)
        #expect(rig.controller.isObservingSlots)
        queue.start()
        #expect(await HostScopeFixtures.eventually { queue.isLive })
        source.push(SlotSnapshot(revision: 2, pools: [], jobs: []))
        #expect(await HostScopeFixtures.eventually { !rig.center.posted.isEmpty })
        #expect(rig.center.posted.first?.identifier == "local|h:s|slot")
        rig.controller.stop()
        #expect(!rig.controller.isObservingSlots)
        await queue.stop()
    }

    @Test func aSlotPostKeepsTheTurnNotificationAndReadingRemovesBoth() {
        let turn = NotificationContent(host: .local, hostName: nil, sessionID: Self.id, title: "t", body: "b")
        let slot = NotificationContent(host: .local, hostName: nil, sessionID: Self.id, title: "t", body: "b", isSlot: true)
        #expect(slot.staleIdentifiers.isEmpty)
        // A turn notification still replaces This Mac's pre-upgrade bare form, never the slot notice.
        #expect(turn.staleIdentifiers == ["h:s"])
        let read = NotificationContent.readIdentifiers(host: .local, session: Self.id)
        #expect(read.contains(turn.identifier))
        #expect(read.contains(slot.identifier))
    }
}
