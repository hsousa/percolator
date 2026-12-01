import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
import UserNotifications
@testable import PercolatorUI

/// #438: the categories and actions both apps (and pushes, #1129/#1130) share, what each notification carries for them,
/// and how a response is answered.
@MainActor @Suite(.timeLimit(.minutes(1))) struct NotificationResponseTests {
    static let host = HostID(rawValue: "h")
    static let studio = HostRef.remote("h-studio")
    static let id = SessionID(host: host, local: "s")
    static let agent = AgentID(host: host, local: "a")

    // MARK: Categories

    private func category(_ id: String) throws -> UNNotificationCategory {
        try #require(NotificationCategories.all.first { $0.identifier == id })
    }

    @Test func theCategoriesAreApprovalQuestionAndPersonWithStableIDs() {
        #expect(NotificationCategories.all.map(\.identifier) == ["approval", "question", "person"])
        #expect(NotificationAction.approvalCategory == "approval")
        #expect(NotificationAction.allowIdentifier == "approval.allow")
        #expect(NotificationAction.denyIdentifier == "approval.deny")
    }

    @Test func anApprovalAllowsAndRepliesOnlyUnlockedAndDeniesWithoutUnlocking() throws {
        let actions = try category("approval").actions
        #expect(actions.map(\.identifier) == ["approval.allow", "approval.deny", "reply"])
        #expect(actions[0].options == [.authenticationRequired])
        #expect(actions[1].options == [])
        #expect(actions[2].options == [.authenticationRequired])
        #expect(actions[2] is UNTextInputNotificationAction)
    }

    @Test func aQuestionTakesOnlyAReply() throws {
        let actions = try category("question").actions
        #expect(actions.map(\.identifier) == ["reply"])
        #expect(actions[0] is UNTextInputNotificationAction)
        #expect(actions[0].options == [.authenticationRequired])
    }

    @Test func aPersonApprovalAllowsOnceUnlockedOrDenies() throws {
        let actions = try category("person").actions
        #expect(actions.map(\.identifier) == ["person.allow", "person.deny"])
        #expect(actions.map(\.title) == ["Allow Once", "Deny"])
        #expect(actions[0].options == [.authenticationRequired])
        #expect(actions[1].options == [.destructive])
    }

    // MARK: Content

    static func question(_ request: String = "q1", detail: String? = "Which store?") -> SessionNotification {
        SessionNotification(
            sessionID: id, kind: .waiting, sessionName: "main", projectName: "demo", detail: detail,
            question: ApprovalRef(agent: agent, request: request))
    }

    @Test func aQuestionShowsItsOwnWordingAndCarriesItsRequestForAReply() {
        let content = NotificationContent.make(from: Self.question(), host: Self.studio, hostName: "Studio")
        #expect(content.body == "Which store?")
        #expect(content.categoryIdentifier == "question")
        #expect(content.userInfo["agent"] == "h:a")
        #expect(content.userInfo["request"] == "q1")
        #expect(content.userInfo[NotificationContent.liveKey] == "question")
    }

    @Test func aQuestionWithoutWordingStillSaysItWaits() {
        let content = NotificationContent.make(from: Self.question(detail: "  "), host: .local, hostName: nil)
        #expect(content.body == "Waiting for you.")
        #expect(content.categoryIdentifier == "question")
    }

    @Test func onlyRequestsAreMarkedLive() {
        let approval = SessionNotification(
            sessionID: Self.id, kind: .waiting, sessionName: "main", projectName: "demo", detail: "ls",
            approval: ApprovalRef(agent: Self.agent, request: "r1"), tool: "Bash")
        #expect(NotificationContent.make(from: approval, host: .local, hostName: nil).userInfo["live"] == "approval")
        let site = SessionNotification(
            sessionID: Self.id, kind: .browserApproval, sessionName: "main", projectName: "demo", detail: nil, title: "a.com")
        #expect(NotificationContent.make(from: site, host: .local, hostName: nil).userInfo["live"] == "site")
        for kind in [SessionNotification.Kind.finished, .stopped, .limitReached, .reportedDone, .terminal] {
            let note = SessionNotification(sessionID: Self.id, kind: kind, sessionName: "main", projectName: "demo", detail: nil)
            #expect(NotificationContent.make(from: note, host: .local, hostName: nil).userInfo["live"] == nil, "\(kind)")
        }
        // A plain wait (nothing pending to reply to) is live but takes no action.
        let wait = SessionNotification(sessionID: Self.id, kind: .waiting, sessionName: "main", projectName: "demo", detail: nil)
        let waitContent = NotificationContent.make(from: wait, host: .local, hostName: nil)
        #expect(waitContent.userInfo["live"] == nil)
        #expect(waitContent.categoryIdentifier == nil)
    }

    @Test func aPersonApprovalCarriesItsCategoryAndIsLive() {
        let request = PersonApprovalRequest(id: "p1", summary: "Pair a device", origin: "from a program", expiresAt: .distantFuture)
        let content = PersonApprovalNotificationContent.make(from: request, host: Self.studio, hostName: "Studio")
        #expect(content.categoryIdentifier == "person")
        #expect(content.userInfo["live"] == "person")
        #expect(content.userInfo[NotificationClick.personApprovalKey] == "p1")
    }

    // MARK: Actions

    private func info(_ extra: [String: String] = [:]) -> [AnyHashable: Any] {
        var info = ["host": Self.studio.rawValue, "session": "h:s", "agent": "h:a", "request": "q1"]
        for (key, value) in extra { info[key] = value }
        return info
    }

    @Test func aReplyCarriesItsTextAndRequest() {
        #expect(NotificationAction(userInfo: info(), actionIdentifier: "reply", text: "use files")
            == .reply(host: Self.studio, session: Self.id, agent: Self.agent, request: "q1", text: "use files"))
    }

    @Test func aReplyWithoutTextOrRequestIsNothing() {
        #expect(NotificationAction(userInfo: info(), actionIdentifier: "reply", text: nil) == nil)
        #expect(NotificationAction(userInfo: info(), actionIdentifier: "reply", text: " \n ") == nil)
        #expect(NotificationAction(userInfo: ["host": Self.studio.rawValue, "session": "h:s"], actionIdentifier: "reply", text: "x") == nil)
    }

    @Test func personActionsAnswerThatHostsRequest() {
        let person: [AnyHashable: Any] = [NotificationClick.personApprovalKey: "p1", NotificationClick.hostKey: Self.studio.rawValue]
        #expect(NotificationAction(userInfo: person, actionIdentifier: "person.allow") == .answerPerson(host: Self.studio, id: "p1", allow: true))
        #expect(NotificationAction(userInfo: person, actionIdentifier: "person.deny") == .answerPerson(host: Self.studio, id: "p1", allow: false))
        #expect(NotificationAction(userInfo: info(), actionIdentifier: "person.allow") == nil, "no person id")
        #expect(NotificationAction(userInfo: [NotificationClick.personApprovalKey: "p1"], actionIdentifier: "person.allow") == nil)
    }

    // MARK: Responder

    @MainActor final class Answerer: ApprovalAnswering {
        var pending: Set<String> = ["q1"]
        var loaded = true
        var replies: [(SessionID, String, String)] = [(SessionID, String, String)]()
        var person: [(String, Bool)] = []
        var personFailure: (any Error)?
        var replyFailure: (any Error)?
        /// Whether `waitUntilLoaded` sees the store load.
        var loadsOnWait = true
        func respondToPending(session: SessionID, requestID: String, decision: PermissionDecision) async throws -> PendingResponse { .sent }
        func replyToPending(session: SessionID, requestID: String, text: String) async throws -> PendingResponse {
            if let replyFailure { throw replyFailure }
            guard loaded else { return .notLoaded }
            guard pending.remove(requestID) != nil else { return .stale }
            replies.append((session, requestID, text))
            return .sent
        }
        func answerPersonApproval(_ id: String, allow: Bool) async throws {
            person.append((id, allow))
            if let personFailure { throw personFailure }
        }
        func currentRequestID(session: SessionID) -> String? { pending.first }
        func waitUntilLoaded(timeout: Duration) async -> Bool {
            if loadsOnWait { loaded = true }
            return loaded
        }
    }

    @Test func aReplyIsSentAndItsNotificationGoes() async {
        let center = FakeCenter()
        let answerer = Answerer()
        let responder = ApprovalResponder(resolve: { $0 == Self.studio ? answerer : nil }, center: center)
        await responder.reply(host: Self.studio, session: Self.id, request: "q1", text: "use files")
        #expect(answerer.replies.map(\.2) == ["use files"])
        #expect(center.removed == [HostSession(host: Self.studio, session: Self.id)])
    }

    @Test func aReplyBeforeTheStoreLoadsWaitsAndIsSentOnce() async {
        let center = FakeCenter()
        let answerer = Answerer()
        answerer.loaded = false
        let responder = ApprovalResponder(resolve: { _ in answerer }, center: center)
        await responder.reply(host: Self.studio, session: Self.id, request: "q1", text: "x")
        #expect(answerer.replies.count == 1)
    }

    @Test func aReplyToAnAnsweredRequestSendsNothingAndDropsItsNotification() async {
        let center = FakeCenter()
        let answerer = Answerer()
        answerer.pending = []
        let responder = ApprovalResponder(resolve: { _ in answerer }, center: center)
        await responder.reply(host: Self.studio, session: Self.id, request: "q1", text: "x")
        #expect(answerer.replies.isEmpty)
        #expect(center.removed == [HostSession(host: Self.studio, session: Self.id)])
    }

    @Test func aReplyForAnUnknownHostDoesNothing() async {
        let center = FakeCenter()
        let responder = ApprovalResponder(resolve: { _ in nil }, center: center)
        await responder.reply(host: Self.studio, session: Self.id, request: "q1", text: "x")
        #expect(center.removed.isEmpty)
    }

    @Test func aPersonAnswerGoesToItsHostAndRemovesItsNotification() async {
        let center = FakeCenter()
        let answerer = Answerer()
        let responder = ApprovalResponder(resolve: { $0 == Self.studio ? answerer : nil }, center: center)
        await responder.answerPerson(host: Self.studio, id: "p1", allow: true)
        #expect(answerer.person.map(\.0) == ["p1"])
        #expect(answerer.person.map(\.1) == [true])
        #expect(center.removedIdentifiers == [["remote:h-studio|person|p1"]])
    }

    @Test func aFailedPersonAnswerKeepsItsNotification() async {
        struct Boom: Error {}
        let center = FakeCenter()
        let answerer = Answerer()
        answerer.personFailure = Boom()
        let responder = ApprovalResponder(resolve: { _ in answerer }, center: center)
        await responder.answerPerson(host: Self.studio, id: "p1", allow: false)
        #expect(answerer.person.count == 1)
        #expect(center.removedIdentifiers.isEmpty)
    }

    @Test func anAlreadyResolvedPersonApprovalCountsAsAnswered() async {
        let center = FakeCenter()
        let answerer = Answerer()
        answerer.personFailure = ProtocolError(code: .notFound, message: "gone")
        let responder = ApprovalResponder(resolve: { _ in answerer }, center: center)
        await responder.answerPerson(host: Self.studio, id: "p1", allow: true)
        #expect(center.removedIdentifiers == [["remote:h-studio|person|p1"]])
    }

    /// One entry point for both apps: a tap comes back to be shown, every action is answered.
    @Test func performReturnsATapAndAnswersEveryAction() async {
        let center = FakeCenter()
        let answerer = Answerer()
        let responder = ApprovalResponder(resolve: { _ in answerer }, center: center)
        let tap = NotificationClick.session(HostSession(host: Self.studio, session: Self.id))
        #expect(await responder.perform(.open(tap)) == tap)
        #expect(await responder.perform(.reply(host: Self.studio, session: Self.id, agent: Self.agent, request: "q1", text: "x")) == nil)
        #expect(answerer.replies.count == 1)
        #expect(await responder.perform(.answerPerson(host: Self.studio, id: "p1", allow: false)) == nil)
        #expect(answerer.person.map(\.1) == [false])
        #expect(await responder.perform(.respond(host: Self.studio, session: Self.id, agent: Self.agent, request: "r1", allow: true)) == nil)
        #expect(center.removed.count == 2, "the reply's and the answer's")
    }

    @Test func aReplyWhoseStoreNeverLoadsOrThatFailsKeepsItsNotification() async {
        let center = FakeCenter()
        let answerer = Answerer()
        answerer.loaded = false
        answerer.loadsOnWait = false
        let responder = ApprovalResponder(resolve: { _ in answerer }, center: center)
        await responder.reply(host: Self.studio, session: Self.id, request: "q1", text: "x")
        #expect(answerer.replies.isEmpty)
        answerer.loaded = true
        answerer.replyFailure = ProtocolError(code: .invalidRequest, message: "bad")
        await responder.reply(host: Self.studio, session: Self.id, request: "q1", text: "x")
        #expect(center.removed.isEmpty)
    }
}
