#if os(macOS)
import AppKit
#endif
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The question card's draft lives on the agent's `AgentSession` (#594): a rebuilt card (session switch, tab move)
/// resumes where the person left off. Pruning is Client's `AgentSessionQuestionDraftTests`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct QuestionDraftBindingTests {
    nonisolated static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")
    nonisolated static let questions = [
        // Header and description in inline Markdown: the hosted card draws every `InlineMarkdownText` (#745).
        UserQuestion(question: "Which `db`?", header: "**Storage**",
                     options: [QuestionOption(label: "SQLite", description: "Uses `sqlite3`")], multiSelect: false),
        UserQuestion(question: "Why?", header: nil, options: [QuestionOption(label: "Speed", description: nil)], multiSelect: false),
    ]
    nonisolated static let request = PermissionRequest(
        id: "q1", toolName: "AskUserQuestion", toolUseID: nil, input: .null, description: nil, questions: questions)

    /// Follows with one snapshot holding `request` pending and a stream that stays open (`feed` keeps it so).
    final class Source: AgentConversationSource {
        let snapshot: ConversationSnapshot
        let events: AsyncStream<AgentStreamEvent>
        let feed: AsyncStream<AgentStreamEvent>.Continuation

        init() {
            snapshot = ConversationSnapshot(agentID: QuestionDraftBindingTests.agent, conversation: Conversation(pendingRequests: [QuestionDraftBindingTests.request]), seq: 1)
            (events, feed) = AsyncStream.makeStream()
        }

        func follow(agent: AgentID) async throws -> (snapshot: ConversationSnapshot, events: AsyncStream<AgentStreamEvent>) { (snapshot, events) }
        func prompt(_ text: String, attachments: [PromptAttachment], declining: String?, delivery: PromptDelivery?, to agent: AgentID) async throws {}
        func interrupt(_ agent: AgentID) async throws {}
        func respond(to requestID: String, decision: PermissionDecision, agent: AgentID) async throws {}
        func unsubscribe(agent: AgentID) async throws {}
        func toolResults(agent: AgentID, ids: [String]) async throws -> AgentToolResults { throw ClientError.unexpectedResponse }
        func history(agent: AgentID, before: Int, limit: Int?) async throws -> AgentHistoryPage { throw ClientError.connectionClosed }
        func stopTask(agent: AgentID, taskID: String) async throws {}
        func taskOutput(agent: AgentID, taskID: String, offset: Int?) async throws -> TaskOutput { throw ClientError.connectionClosed }
        func queueSendNow(agent: AgentID, id: String, deliver: Bool) async throws {}
        func queueCancel(agent: AgentID, id: String) async throws {}
        func queueTake(agent: AgentID, id: String) async throws -> QueueTaken { throw ClientError.connectionClosed }
    }

    static var onPageTwo: QuestionDraft {
        var draft = QuestionDraft(requests: [request])
        draft.pick(option: 0, question: 0)
        draft.next()
        draft.setOther("because", question: 1)
        return draft
    }

    func liveSession(_ source: Source) async -> AgentSession {
        let session = AgentSession(agent: Self.agent, source: { source }, flushInterval: .zero)
        session.start()
        _ = await waitUntil { session.phase == .live }
        return session
    }

    @Test func aCardsWritesReachTheSessionAndARebuiltCardReadsThem() async {
        let source = Source()
        let session = await liveSession(source)
        let first = session.questionDraftBinding(for: [Self.request])
        #expect(first.wrappedValue == QuestionDraft(requests: [Self.request]))
        first.wrappedValue = Self.onPageTwo
        let rebuilt = session.questionDraftBinding(for: [Self.request])
        #expect(rebuilt.wrappedValue == Self.onPageTwo)
        #expect(rebuilt.wrappedValue.page == 1)
        #expect(rebuilt.wrappedValue.otherText(question: 1) == "because")
        await session.stop()
    }

    #if os(macOS)
    /// Hosts the card the way the agent surface does, then tears it down (a session switch). Returns the drafts the card
    /// read while it was up.
    func hostAndTearDown(_ session: AgentSession) async -> [QuestionDraft] {
        let reads = Reads()
        let stored = session.questionDraftBinding(for: [Self.request])
        let draft = Binding(get: { reads.values.append(stored.wrappedValue); return stored.wrappedValue }, set: { stored.wrappedValue = $0 })
        let view = QuestionBlock(draft: draft, isResponding: false, bindsShortcuts: false) {}
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.contentView?.layoutSubtreeIfNeeded()
        await runMainLoop(for: 0.05)
        window.contentView = nil
        window.close()
        return reads.values
    }

    @MainActor final class Reads { var values: [QuestionDraft] = [] }

    @Test func aDraftOnPageTwoSurvivesTheCardBeingTornDownAndHostedAgain() async {
        let source = Source()
        let session = await liveSession(source)
        session.setQuestionDraft(Self.onPageTwo)
        let first = await hostAndTearDown(session)
        let second = await hostAndTearDown(session)
        // Each card drew the session's draft (question 2, its typed answer), never a fresh one on question 1.
        #expect(!first.isEmpty && first.allSatisfy { $0 == Self.onPageTwo })
        #expect(!second.isEmpty && second.allSatisfy { $0 == Self.onPageTwo })
        #expect(session.questionDraft == Self.onPageTwo)
        await session.stop()
    }
    #endif
}
