import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// `AgentSession.questionDrafts` (#594): a question card's answers outlive its view while the request is pending, and go
/// once it isn't.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSessionQuestionDraftTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")
    static let questions = [
        UserQuestion(question: "Which db?", header: nil, options: [QuestionOption(label: "SQLite", description: nil)], multiSelect: false),
        UserQuestion(question: "Why?", header: nil, options: [QuestionOption(label: "Speed", description: nil)], multiSelect: false),
    ]

    static func question(_ id: String) -> PermissionRequest {
        PermissionRequest(id: id, toolName: "AskUserQuestion", toolUseID: nil, input: .null, description: nil, questions: questions)
    }

    static func snapshot(seq: UInt64, pending: [String]) -> ConversationSnapshot {
        ConversationSnapshot(agentID: agent, conversation: Conversation(pendingRequests: pending.map(question)), seq: seq)
    }

    static func event(_ seq: UInt64, _ event: AgentEvent) -> AgentStreamEvent {
        AgentStreamEvent(agentID: agent, seq: seq, event: event)
    }

    /// Question 1 answered, the card on question 2 with notes typed there.
    static var onPageTwo: QuestionDraft {
        var draft = QuestionDraft(questions: questions)
        draft.pick(option: 0, question: 0)
        draft.next()
        draft.setNotes("half done", question: 1)
        return draft
    }

    func makeSession(_ source: FakeAgentSource) -> AgentSession {
        AgentSession(agent: Self.agent, source: { source }, flushInterval: .zero, backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1)))
    }

    @Test func aDraftStaysWhileItsRequestIsPending() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1, pending: ["q1"]), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        session.setQuestionDraft(Self.onPageTwo, for: "q1")
        feed.yield(Self.event(2, .userMessage(UserMessage(id: "u", text: "meanwhile", parentToolUseID: nil))))
        await waitUntil { session.conversation.items.count == 1 }
        #expect(session.questionDrafts["q1"] == Self.onPageTwo)
        #expect(session.questionDrafts["q1"]?.page == 1)
        await session.stop()
    }

    @Test func aResolvedRequestDropsOnlyItsDraft() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1, pending: ["q1", "q2"]), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        session.setQuestionDraft(Self.onPageTwo, for: "q1")
        session.setQuestionDraft(Self.onPageTwo, for: "q2")
        feed.yield(Self.event(2, .permissionResolved(PermissionResolution(requestID: "q1", outcome: .answered))))
        await waitUntil { session.conversation.pendingRequests.count == 1 }
        #expect(session.questionDrafts["q1"] == nil)
        #expect(session.questionDrafts["q2"] == Self.onPageTwo)
        await session.stop()
    }

    @Test func aTurnEndDropsEveryDraft() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1, pending: ["q1"]), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        session.setQuestionDraft(Self.onPageTwo, for: "q1")
        feed.yield(Self.event(2, .turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: nil, costUSD: nil))))
        await waitUntil { session.conversation.pendingRequests.isEmpty }
        #expect(session.questionDrafts.isEmpty)
        await session.stop()
    }

    @Test func aReconnectSnapshotWithoutTheRequestDropsItsDraft() async {
        let source = FakeAgentSource()
        let (first, firstFeed) = FakeAgentSource.makeStream()
        let (second, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1, pending: ["q1", "q2"]), first))
        source.enqueue(.stream(Self.snapshot(seq: 5, pending: ["q2"]), second))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        session.setQuestionDraft(Self.onPageTwo, for: "q1")
        session.setQuestionDraft(Self.onPageTwo, for: "q2")
        firstFeed.finish()
        await waitUntil { session.conversation.pendingRequests.count == 1 && session.phase == .live }
        #expect(source.follows == 2)
        #expect(session.questionDrafts["q1"] == nil)
        #expect(session.questionDrafts["q2"] == Self.onPageTwo)
        await session.stop()
    }

    @Test func aDraftForARequestThatIsNotPendingIsIgnored() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1, pending: ["q1"]), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        // A card's late write after its request went (answered elsewhere) must not leave a draft behind.
        session.setQuestionDraft(Self.onPageTwo, for: "gone")
        #expect(session.questionDrafts["gone"] == nil)
        await session.stop()
    }

    @Test func aRequestWithoutADraftStartsFreshAndOneWithADraftResumes() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1, pending: ["q1"]), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(session.questionDraft(for: Self.question("q1")) == QuestionDraft(questions: Self.questions))
        session.setQuestionDraft(Self.onPageTwo, for: "q1")
        #expect(session.questionDraft(for: Self.question("q1")) == Self.onPageTwo)
        await session.stop()
    }

    @Test func aRequestAskedAgainWithOtherQuestionsDropsItsDraft() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1, pending: ["q1"]), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        session.setQuestionDraft(Self.onPageTwo, for: "q1")
        // The same id now asking other questions: the kept draft's pages and answers don't fit them.
        var other = Self.question("q1")
        other.questions = [Self.questions[1]]
        feed.yield(Self.event(2, .permissionRequested(other)))
        await waitUntil { session.conversation.pendingRequests.first?.questions?.count == 1 }
        #expect(session.questionDrafts["q1"] == nil)
        #expect(session.questionDraft(for: other) == QuestionDraft(questions: [Self.questions[1]]))
        // A card still showing the old questions can't put its draft back.
        session.setQuestionDraft(Self.onPageTwo, for: "q1")
        #expect(session.questionDrafts["q1"] == nil)
        await session.stop()
    }
}
