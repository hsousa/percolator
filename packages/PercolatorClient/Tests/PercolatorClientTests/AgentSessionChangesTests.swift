import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// `AgentSession.conversationRevision` / `conversationChanges(since:)` (#628): what each publish changed.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSessionChangesTests {
    typealias Fixtures = AgentSessionTests

    func makeSession(_ source: FakeAgentSource, flush: Duration = .zero) -> AgentSession {
        AgentSession(agent: Fixtures.agent, source: { source }, flushInterval: flush, backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1)))
    }

    @Test func eachPublishIsARevisionWithTheItemsItChanged() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Fixtures.window(["u0"], from: 5, hasMore: true), stream))
        let session = makeSession(source)
        #expect(session.conversationChanges(since: session.conversationRevision) == ConversationChanges())
        session.start()
        await waitUntil { session.phase == .live }
        let afterSnapshot = session.conversationRevision
        // The snapshot replaced everything: nothing before it says what changed.
        #expect(session.conversationChanges(since: afterSnapshot - 1) == nil)

        feed.yield(Fixtures.event(2, .messageStarted(MessageStart(messageID: "m", parentToolUseID: nil))))
        await waitUntil { session.conversation.items.count == 2 }
        feed.yield(Fixtures.event(3, Fixtures.delta("hi")))
        await waitUntil { session.conversation.items.last.map { if case .assistant(let m) = $0 { !m.blocks.isEmpty } else { false } } ?? false }
        feed.yield(Fixtures.event(4, .toolResult(ToolResult(toolUseID: "t", content: "", isError: false, truncated: false))))
        await waitUntil { session.conversation.toolResults["t"] != nil }
        #expect(session.conversationChanges(since: afterSnapshot) == ConversationChanges(items: IndexSet([6]), toolIDs: ["t"]))
        await session.stop()
    }

    @Test func anOlderPageInFrontIsAReset() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Fixtures.window(["u2", "u3"], from: 2, hasMore: true), stream))
        source.enqueuePage(Fixtures.page(["u0", "u1"], from: 0, hasMore: false))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        let before = session.conversationRevision
        #expect(await session.loadOlder())
        #expect(session.conversationRevision > before)
        #expect(session.conversationChanges(since: before) == nil)
        #expect(session.conversationChanges(since: session.conversationRevision) == ConversationChanges())
        await session.stop()
    }
}
