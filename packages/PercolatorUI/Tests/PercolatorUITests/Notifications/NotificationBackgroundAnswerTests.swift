import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
import UserNotifications
@testable import PercolatorUI

/// #1130: answering from a notification (a push with the app suspended or killed included): the host's link held for
/// the answer, a time budget, and a follow-up notification when the answer can't land.
@MainActor @Suite(.timeLimit(.minutes(1))) struct NotificationBackgroundAnswerTests {
    static let host = HostID(rawValue: "h")
    static let studio = HostRef.remote("h-studio")
    static let id = SessionID(host: host, local: "s")
    static let agent = AgentID(host: host, local: "a")
    typealias Answerer = NotificationControllerTests.FakeAnswerer

    /// Counts holds and releases of each host's link.
    @MainActor final class Links {
        var held: [HostRef] = []
        var released: [HostRef] = []
        func hold(_ ref: HostRef) -> HostLinkHold? {
            held.append(ref)
            return HostLinkHold { [weak self] in self?.released.append(ref) }
        }
    }

    private func responder(
        _ answerer: (any ApprovalAnswering)?, center: FakeCenter, links: Links = Links(),
        clock: any Clock<Duration> = ContinuousClock(), budget: Duration = .seconds(20)
    ) -> ApprovalResponder {
        ApprovalResponder(
            resolve: { _ in answerer }, center: center, hold: { links.hold($0) },
            hostName: { $0 == Self.studio ? "Studio" : nil }, clock: clock, budget: budget)
    }

    private func pending(_ current: String?) -> Answerer {
        let answerer = Answerer()
        answerer.modelsPending = true
        answerer.current = current
        return answerer
    }

    // MARK: Link

    @Test func anAnswerHoldsItsHostsLinkUntilItIsSent() async {
        let center = FakeCenter()
        let links = Links()
        let answerer = pending("r1")
        await responder(answerer, center: center, links: links).respond(host: Self.studio, session: Self.id, agent: Self.agent, request: "r1", allow: true)
        #expect(answerer.answers.map(\.2) == [.allow])
        #expect(links.held == [Self.studio])
        #expect(links.released == [Self.studio])
        #expect(center.posted.isEmpty, "answered: no follow-up")
        #expect(center.removed == [HostSession(host: Self.studio, session: Self.id)])
    }

    @Test func aReplyAndAPersonAnswerHoldTheLinkToo() async {
        let center = FakeCenter()
        let links = Links()
        let responder = responder(NotificationResponseTests.Answerer(), center: center, links: links)
        await responder.reply(host: Self.studio, session: Self.id, agent: Self.agent, request: "q1", text: "use files")
        await responder.answerPerson(host: Self.studio, id: "p1", allow: true)
        #expect(links.held == [Self.studio, Self.studio])
        #expect(links.released == [Self.studio, Self.studio])
    }

    @Test func anUnknownHostHoldsNothing() async {
        let center = FakeCenter()
        let links = Links()
        await responder(nil, center: center, links: links).respond(host: Self.studio, session: Self.id, agent: Self.agent, request: "r1", allow: true)
        #expect(links.held.isEmpty)
        #expect(center.posted.isEmpty)
    }

    // MARK: Follow-ups

    /// The host never answers its hello within the budget: a notification that opens the session says so.
    @Test func anUnreachableHostPostsATapToAnswerFollowUp() async throws {
        let center = FakeCenter()
        let links = Links()
        let answerer = pending("r1")
        answerer.loaded = false
        await responder(answerer, center: center, links: links, budget: .seconds(7))
            .respond(host: Self.studio, session: Self.id, agent: Self.agent, request: "r1", allow: true)
        #expect(answerer.waits == [.seconds(7)])
        #expect(answerer.answers.isEmpty)
        #expect(links.released == [Self.studio])
        let followUp = try #require(center.posted.first)
        #expect(center.posted.count == 1)
        #expect(followUp.title == "Studio")
        #expect(followUp.body == "Couldn't reach Studio. Tap to answer.")
        #expect(followUp.categoryIdentifier == nil, "no actions: a tap opens the session")
        #expect(followUp.userInfo["live"] == nil, "never withdrawn by a reconcile")
        #expect(NotificationClick(userInfo: followUp.userInfo) == .session(HostSession(host: Self.studio, session: Self.id), agent: Self.agent))
        #expect(followUp.identifier == NotificationContent.identifier(host: Self.studio, session: Self.id, agent: Self.agent), "read with its agent")
    }

    @Test func anAlreadyAnsweredRequestSaysSo() async throws {
        let center = FakeCenter()
        await responder(pending(nil), center: center).respond(host: Self.studio, session: Self.id, agent: Self.agent, request: "r1", allow: false)
        #expect(try #require(center.posted.first).body == "Already answered elsewhere.")
        #expect(center.removed == [HostSession(host: Self.studio, session: Self.id)])
    }

    /// A newer request replaced the one tapped: its own notification shows; a follow-up would replace it.
    @Test func aStaleTapWithANewerRequestPostsNothing() async {
        let center = FakeCenter()
        await responder(pending("r2"), center: center).respond(host: Self.studio, session: Self.id, agent: Self.agent, request: "r1", allow: true)
        #expect(center.posted.isEmpty)
        #expect(center.removed.isEmpty)
    }

    @Test func aRefusedAnswerSaysItCouldNotAnswer() async throws {
        let center = FakeCenter()
        let answerer = pending("r1")
        answerer.failure = ProtocolError(code: .invalidRequest, message: "no")
        await responder(answerer, center: center).respond(host: Self.studio, session: Self.id, agent: Self.agent, request: "r1", allow: true)
        #expect(try #require(center.posted.first).body == "Couldn't answer on Studio. Tap to answer.")
    }

    /// The link dropped under the request: a reach problem, not a refusal.
    @Test func aDroppedLinkIsUnreachableNotARefusal() async throws {
        let center = FakeCenter()
        let answerer = pending("r1")
        answerer.failure = ClientError.connectionClosed
        await responder(answerer, center: center).respond(host: Self.studio, session: Self.id, agent: Self.agent, request: "r1", allow: true)
        #expect(try #require(center.posted.first).body == "Couldn't reach Studio. Tap to answer.")
    }

    @Test func aReplyThatCantLandSaysSo() async throws {
        let center = FakeCenter()
        let answerer = NotificationResponseTests.Answerer()
        answerer.pending = []
        await responder(answerer, center: center).reply(host: Self.studio, session: Self.id, agent: Self.agent, request: "q1", text: "x")
        #expect(try #require(center.posted.last).body == "Reply not sent: already answered elsewhere.")
        answerer.pending = ["q1"]
        answerer.loaded = false
        answerer.loadsOnWait = false
        await responder(answerer, center: center).reply(host: Self.studio, session: Self.id, agent: Self.agent, request: "q1", text: "x")
        #expect(try #require(center.posted.last).body == "Couldn't reach Studio. Tap to answer.")
        #expect(center.posted.count == 2)
    }

    @Test func thisMacIsNamedWhenItIsTheHost() async throws {
        let center = FakeCenter()
        let answerer = pending("r1")
        answerer.loaded = false
        await responder(answerer, center: center).respond(host: .local, session: Self.id, agent: Self.agent, request: "r1", allow: true)
        #expect(try #require(center.posted.first).body == "Couldn't reach This Mac. Tap to answer.")
    }

    // MARK: Budget

    /// Loaded, but the answer's ack never comes: given up once the budget runs out, link released, follow-up posted.
    @Test func anAnswerWhoseAckNeverComesGivesUpAtTheBudget() async throws {
        let center = FakeCenter()
        let links = Links()
        let clock = ManualClock()
        let answerer = Hanging()
        let responder = responder(answerer, center: center, links: links, clock: clock, budget: .seconds(20))
        let answering = Task { await responder.respond(host: Self.studio, session: Self.id, agent: Self.agent, request: "r1", allow: true) }
        await clock.waitForSleepers()
        #expect(await waitFor { answerer.sent })
        clock.advance(by: .seconds(19))
        #expect(links.released.isEmpty)
        clock.advance(by: .seconds(1))
        await answering.value
        #expect(links.released == [Self.studio])
        #expect(try #require(center.posted.first).body == "Couldn't reach Studio. Tap to answer.")
        #expect(await waitFor { answerer.cancelled }, "the answer is cancelled at the budget")
        #expect(center.removed.isEmpty)
        // It landed after all (the request didn't observe the cancel): the follow-up goes.
        answerer.finish()
        #expect(await waitFor { center.removed == [HostSession(host: Self.studio, session: Self.id)] })
    }

    /// Answers once loaded, but its `agent.respond` never returns until `finish()`.
    @MainActor final class Hanging: ApprovalAnswering {
        private(set) var sent = false
        private(set) var cancelled = false
        private var continuation: CheckedContinuation<Void, Never>?
        private var finished = false
        func respondToPending(session: SessionID, agent: AgentID, requestID: String, decision: PermissionDecision) async throws -> PendingResponse {
            sent = true
            if !finished {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation = $0 }
                } onCancel: {
                    Task { @MainActor in self.cancelled = true }
                }
            }
            return .sent
        }
        func replyToPending(session: SessionID, agent: AgentID, requestID: String, text: String) async throws -> PendingResponse { .stale }
        func answerPersonApproval(_ id: String, allow: Bool) async throws {}
        func currentRequestID(session: SessionID, agent: AgentID?) -> String? { nil }
        func waitUntilLoaded(timeout: Duration) async -> Bool { true }
        func finish() {
            finished = true
            continuation?.resume()
            continuation = nil
        }
    }

    // MARK: App lock

    /// With the app lock on (#432), every action opens the app (`.foreground`) under the same ids.
    @Test func lockedCategoriesOpenTheAppUnderTheSameIDs() {
        let locked = NotificationCategories.all(opensApp: true)
        #expect(locked.map(\.identifier) == NotificationCategories.all.map(\.identifier))
        for category in locked {
            let open = NotificationCategories.all.first { $0.identifier == category.identifier }
            #expect(category.actions.map(\.identifier) == open?.actions.map(\.identifier))
            for action in category.actions { #expect(action.options.contains(.foreground), "\(action.identifier)") }
        }
        #expect(NotificationCategories.all(opensApp: false).flatMap(\.actions).allSatisfy { !$0.options.contains(.foreground) })
    }

    /// Locked, an action only shows what it is about: nothing is answered before the person unlocks the app.
    @Test func lockedActionsOnlyOpen() {
        let session = HostSession(host: Self.studio, session: Self.id)
        #expect(NotificationAction.respond(host: Self.studio, session: Self.id, agent: Self.agent, request: "r1", allow: true).opening
            == .open(.session(session, agent: Self.agent)))
        #expect(NotificationAction.reply(host: Self.studio, session: Self.id, agent: Self.agent, request: "q1", text: "x").opening
            == .open(.session(session, agent: Self.agent)))
        #expect(NotificationAction.answerPerson(host: Self.studio, id: "p1", allow: true).opening == .open(.personApproval(Self.studio)))
        #expect(NotificationAction.open(.pairing("x")).opening == .open(.pairing("x")))
    }
}
