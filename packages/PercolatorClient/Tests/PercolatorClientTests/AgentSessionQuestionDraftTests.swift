import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// `AgentSession.questionDraft` (#594): a question card's answers outlive its view while the request is pending, and go
/// once it isn't.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSessionQuestionDraftTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")
    nonisolated static let questions = [
        UserQuestion(question: "Which db?", header: nil, options: [QuestionOption(label: "SQLite", description: nil)], multiSelect: false),
        UserQuestion(question: "Why?", header: nil, options: [QuestionOption(label: "Speed", description: nil)], multiSelect: false),
    ]

    nonisolated static func question(_ id: String) -> PermissionRequest {
        PermissionRequest(id: id, toolName: "AskUserQuestion", toolUseID: nil, input: .null, description: nil, questions: questions)
    }

    static func snapshot(seq: UInt64, pending: [String]) -> ConversationSnapshot {
        ConversationSnapshot(agentID: agent, conversation: Conversation(pendingRequests: pending.map(question)), seq: seq)
    }

    static func event(_ seq: UInt64, _ event: AgentEvent) -> AgentStreamEvent {
        AgentStreamEvent(agentID: agent, seq: seq, event: event)
    }

    /// `ids`' card: the first question of the first request answered, the second shown with notes typed there.
    nonisolated static func onPageTwo(_ ids: String...) -> QuestionDraft {
        var draft = QuestionDraft(requests: ids.map(question))
        draft.pick(option: 0, question: 0)
        draft.next()
        draft.setNotes("half done", question: 1)
        return draft
    }

    /// `ids`' card with every question answered.
    nonisolated static func complete(_ ids: String...) -> QuestionDraft {
        var draft = QuestionDraft(requests: ids.map(question))
        for index in draft.questions.indices { draft.pick(option: 0, question: index) }
        return draft
    }

    static func resolved(_ seq: UInt64, _ id: String) -> AgentStreamEvent {
        event(seq, .permissionResolved(PermissionResolution(requestID: id, outcome: .answered)))
    }

    /// A live session with `pending` waiting, fed by hand.
    func live(_ pending: String...) async -> (AgentSession, FakeAgentSource, AsyncStream<AgentStreamEvent>.Continuation) {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1, pending: pending), stream))
        let session = AgentSession(agent: Self.agent, source: { source }, flushInterval: .zero,
                                   backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1)))
        session.start()
        await waitUntil { session.phase == .live }
        return (session, source, feed)
    }

    @Test func aDraftStaysWhileItsRequestIsPending() async {
        let (session, _, feed) = await live("q1")
        #expect(session.questionDraft == QuestionDraft(requests: [Self.question("q1")]))
        session.setQuestionDraft(Self.onPageTwo("q1"))
        feed.yield(Self.event(2, .userMessage(UserMessage(id: "u", text: "meanwhile", parentToolUseID: nil))))
        await waitUntil { session.conversation.items.count == 1 }
        #expect(session.questionDraft == Self.onPageTwo("q1"))
        await session.stop()
    }

    /// #1703: a request arriving while the person answers adds its questions; nothing they did moves.
    @Test func anArrivingRequestJoinsTheCard() async {
        let (session, _, feed) = await live("q1")
        session.setQuestionDraft(Self.onPageTwo("q1"))
        feed.yield(Self.event(2, .permissionRequested(Self.question("q2"))))
        await waitUntil { session.pendingRequests.count == 2 }
        #expect(session.questionDraft == Self.onPageTwo("q1", "q2"))
        // A view's late write of the shorter card is dropped.
        session.setQuestionDraft(Self.complete("q1"))
        #expect(session.questionDraft == Self.onPageTwo("q1", "q2"))
        await session.stop()
    }

    @Test func aRequestResolvedElsewhereTakesOnlyItsQuestions() async {
        let (session, _, feed) = await live("q1", "q2")
        session.setQuestionDraft(Self.complete("q1", "q2"))
        feed.yield(Self.resolved(2, "q1"))
        await waitUntil { session.pendingRequests.count == 1 }
        #expect(session.questionDraft.requestIDs == ["q2"])
        #expect(session.questionDraft.isComplete)
        #expect(session.questionDraft.id == "q1", "the same card goes on")
        await session.stop()
    }

    @Test func aTurnEndDropsTheDraft() async {
        let (session, _, feed) = await live("q1")
        session.setQuestionDraft(Self.onPageTwo("q1"))
        feed.yield(Self.event(2, .turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil))))
        await waitUntil { session.pendingRequests.isEmpty }
        #expect(session.questionDraft.questions.isEmpty)
        session.setQuestionDraft(Self.onPageTwo("q1"))
        #expect(session.questionDraft.questions.isEmpty, "a late write leaves nothing behind")
        await session.stop()
    }

    @Test func aReconnectSnapshotWithoutTheRequestDropsItsAnswers() async {
        let (session, source, feed) = await live("q1", "q2")
        let (second, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 5, pending: ["q2"]), second))
        session.setQuestionDraft(Self.complete("q1", "q2"))
        feed.finish()
        await waitUntil { session.pendingRequests.count == 1 && session.phase == .live }
        #expect(source.follows == 2)
        #expect(session.questionDraft.requestIDs == ["q2"])
        #expect(session.questionDraft.isComplete)
        await session.stop()
    }

    @Test func aRequestAskedAgainWithOtherQuestionsDropsItsAnswers() async {
        let (session, _, feed) = await live("q1")
        session.setQuestionDraft(Self.onPageTwo("q1"))
        var other = Self.question("q1")
        other.questions = [Self.questions[1]]
        feed.yield(Self.event(2, .permissionRequested(other)))
        await waitUntil { session.pendingRequests.first?.questions?.count == 1 }
        #expect(session.questionDraft == QuestionDraft(requests: [other]))
        // A card still showing the old questions can't put its answers back.
        session.setQuestionDraft(Self.onPageTwo("q1"))
        #expect(session.questionDraft == QuestionDraft(requests: [other]))
        await session.stop()
    }

    // MARK: Submit (#1703)

    @Test func submitAnswersEachRequestAndTheCardHoldsStillUntilAllAreGone() async {
        let (session, source, feed) = await live("q1", "q2")
        await session.submitQuestions()
        #expect(source.recorded.responses.isEmpty, "nothing answered yet: nothing is sent")
        let card = Self.complete("q1", "q2")
        session.setQuestionDraft(card)
        await session.submitQuestions()
        #expect(source.recorded.responses == ["q1", "q2"])
        let own = PermissionDecision.answers([QuestionAnswer(question: "Which db?", answer: "SQLite"), QuestionAnswer(question: "Why?", answer: "Speed")])
        #expect(source.recorded.decisions == ["q1": own, "q2": own])
        #expect(session.areQuestionsSubmitted)
        var edited = card
        edited.setNotes("too late", question: 3)
        session.setQuestionDraft(edited)
        #expect(session.questionDraft == card, "what shows is what was sent")
        feed.yield(Self.resolved(2, "q1"))
        await waitUntil { session.pendingRequests.count == 1 }
        #expect(session.questionDraft == card)
        #expect(session.areQuestionsSubmitted)
        await session.submitQuestions()
        #expect(source.recorded.responses.count == 2, "a second submit is dropped")
        // One that arrives now is a new card, not a tab of the submitted one.
        feed.yield(Self.event(3, .permissionRequested(Self.question("q3"))))
        await waitUntil { session.pendingRequests.count == 2 }
        #expect(session.questionDraft == card)
        feed.yield(Self.resolved(4, "q2"))
        await waitUntil { session.pendingRequests.count == 1 }
        #expect(!session.areQuestionsSubmitted)
        #expect(session.questionDraft == QuestionDraft(requests: [Self.question("q3")]))
        #expect(session.questionDraft.id == "q3")
        await session.stop()
    }

    @Test func aFailedAnswerKeepsWhatWasNotSent() async {
        let (session, source, feed) = await live("q1", "q2", "q3")
        session.setQuestionDraft(Self.complete("q1", "q2", "q3"))
        source.failResponds(to: "q2", with: ProtocolError(code: .internalError, message: "boom"))
        await session.submitQuestions()
        #expect(source.recorded.responses == ["q1", "q2"], "it stops at the failure")
        #expect(session.failure == "boom")
        feed.yield(Self.resolved(2, "q1"))
        await waitUntil { session.pendingRequests.count == 2 }
        #expect(!session.areQuestionsSubmitted)
        #expect(session.questionDraft.requestIDs == ["q2", "q3"])
        #expect(session.questionDraft.isComplete)
        source.failResponds(to: "q2", with: nil)
        await session.submitQuestions()
        #expect(source.recorded.responses == ["q1", "q2", "q2", "q3"])
        await session.stop()
    }

    /// The answered request's end and a new ask under its id land in one publish: the card isn't stuck as submitted.
    @Test func anAnsweredIDAskingAgainIsANewCard() async {
        let (session, _, feed) = await live("q1")
        session.setQuestionDraft(Self.complete("q1"))
        await session.submitQuestions()
        #expect(session.areQuestionsSubmitted)
        var other = Self.question("q1")
        other.questions = [Self.questions[1]]
        feed.yield(Self.event(2, .permissionRequested(other)))
        await waitUntil { session.pendingRequests.first?.questions?.count == 1 }
        #expect(!session.areQuestionsSubmitted)
        #expect(session.questionDraft == QuestionDraft(requests: [other]))
        await session.stop()
    }

    /// Answered in another window meanwhile: not a failure, the others still go.
    @Test func aRequestAnsweredElsewhereDoesNotStopTheRest() async {
        let (session, source, _) = await live("q1", "q2")
        session.setQuestionDraft(Self.complete("q1", "q2"))
        source.failResponds(to: "q1", with: ProtocolError(code: .notFound, message: "gone"))
        await session.submitQuestions()
        #expect(source.recorded.responses == ["q1", "q2"])
        #expect(session.failure == nil)
        await session.stop()
    }
}

/// `QuestionDraft` over several requests (#1703).
@Suite(.timeLimit(.minutes(1))) struct QuestionDraftRequestsTests {
    typealias S = AgentSessionQuestionDraftTests

    @Test func aRequestIsDeniedOnlyWhenAllItsOwnQuestionsAreSkipped() throws {
        var draft = QuestionDraft(requests: [S.question("q1"), S.question("q2")])
        #expect(draft.decisions() == nil)
        _ = draft.skip()
        _ = draft.skip()
        #expect(draft.page == 2)
        draft.pick(option: 0, question: 2)
        draft.next()
        let isDone = draft.skip()
        #expect(isDone, "none left open")
        let decisions = try #require(draft.decisions())
        #expect(decisions.map(\.requestID) == ["q1", "q2"])
        #expect(decisions.map(\.decision) == [
            QuestionDraft.skipDecision,
            .answers([QuestionAnswer(question: "Which db?", answer: "SQLite"), QuestionAnswer(question: "Why?", answer: QuestionDraft.skipMessage)]),
        ])
    }

    @Test func theShownQuestionStaysAsRequestsComeAndGo() throws {
        var draft = QuestionDraft(requests: [S.question("q1"), S.question("q2")])
        draft.show(page: 3)
        draft.setOther("typed", question: 3)
        let key = try #require(draft.key(question: 3))
        let shifted = draft.reconciled(with: [S.question("q2"), S.question("q3")])
        #expect(shifted.page == 1)
        #expect(shifted.otherText(question: 1) == "typed")
        #expect(shifted.index(of: key) == 1)
        #expect(shifted.questions.count == 4)
        // Its request gone: the first question still open shows.
        draft.pick(option: 0, question: 0)
        let left = draft.reconciled(with: [S.question("q1")])
        #expect(left.page == 1)
        #expect(left.index(of: key) == nil)
    }

    @Test func noRequestLeftIsAFreshCard() {
        let next = S.complete("q1").reconciled(with: [S.question("q2")])
        #expect(next == QuestionDraft(requests: [S.question("q2")]))
        #expect(S.complete("q1").reconciled(with: []).questions.isEmpty)
    }

    @Test func anApprovalAddsNoQuestions() {
        let approval = PermissionRequest(id: "a", toolName: "Bash", toolUseID: nil, input: .null, description: nil, questions: nil)
        #expect(QuestionDraft(requests: [approval, S.question("q1")]).requestIDs == ["q1"])
    }
}
