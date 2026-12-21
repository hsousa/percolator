import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSessionQueueTests {
    static let agent = AgentSessionTests.agent

    static func queue(_ ids: String..., paused: Bool = false) -> PromptQueue {
        PromptQueue(items: ids.map { QueuedPrompt(id: $0, text: "text \($0)", queuedAt: Date(timeIntervalSince1970: 100)) }, paused: paused)
    }

    func makeSession(_ source: FakeAgentSource, queue: PromptQueue? = nil) async -> (AgentSession, AsyncStream<AgentStreamEvent>.Continuation) {
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(ConversationSnapshot(agentID: Self.agent, conversation: Conversation(queue: queue), seq: 1), stream))
        let session = AgentSession(
            agent: Self.agent, source: { source }, flushInterval: .zero, backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1)))
        session.start()
        await waitUntil { session.phase == .live }
        return (session, feed)
    }

    @Test(.timeLimit(.minutes(1)))
    func queueMirrorsTheSnapshotAndFollowsQueueChangedEvents() async {
        let source = FakeAgentSource()
        let (session, feed) = await makeSession(source, queue: Self.queue("a"))
        #expect(session.queue.items.map(\.id) == ["a"])
        feed.yield(AgentSessionTests.event(2, .queueChanged(Self.queue("a", "b", paused: true))))
        await waitUntil { session.queue.items.count == 2 }
        #expect(session.queue.paused)
        feed.yield(AgentSessionTests.event(3, .queueChanged(PromptQueue())))
        await waitUntil { session.queue.isEmpty }
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func queueIsEmptyWithoutOne() async {
        let (session, _) = await makeSession(FakeAgentSource())
        #expect(session.queue.isEmpty)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func sendNowAndCancelCallTheSource() async {
        let source = FakeAgentSource()
        let (session, _) = await makeSession(source, queue: Self.queue("a", "b"))
        #expect(await session.sendNow("a"))
        await session.cancelQueued("b")
        #expect(source.recorded.queueCalls == ["sendNow:a", "cancel:b"])
        #expect(session.failure == nil)
        await session.stop()
    }

    /// #1512: Send now into the running turn is its own request; a plain one interrupts.
    @Test(.timeLimit(.minutes(1)))
    func sendNowIntoTheTurnAsksForADelivery() async {
        let source = FakeAgentSource()
        let (session, _) = await makeSession(source, queue: Self.queue("a", "b"))
        #expect(await session.sendNow("a", deliver: true))
        #expect(await session.sendNow("b"))
        #expect(source.recorded.queueCalls == ["deliver:a", "sendNow:b"])
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func takeReturnsTheTextAndAttachments() async {
        let source = FakeAgentSource()
        let attachment = PromptAttachment(number: 1, id: AttachmentID(hashing: Data([1])))
        source.takes("hello", attachments: [attachment])
        let (session, _) = await makeSession(source, queue: Self.queue("a"))
        #expect(await session.takeQueued("a") == QueueTaken(text: "hello", attachments: [attachment]))
        #expect(source.recorded.queueCalls == ["take:a"])
        #expect(session.failure == nil)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aNotFoundTakeIsNilAndSilent() async {
        let source = FakeAgentSource()
        source.failQueueCalls(with: ProtocolError(code: .notFound, message: "gone"))
        let (session, _) = await makeSession(source, queue: Self.queue("a"))
        #expect(await session.takeQueued("a") == nil)
        #expect(session.failure == nil)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aNotFoundCancelIsSilent() async {
        let source = FakeAgentSource()
        source.failQueueCalls(with: ProtocolError(code: .notFound, message: "gone"))
        let (session, _) = await makeSession(source, queue: Self.queue("a"))
        await session.cancelQueued("a")
        #expect(session.failure == nil)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aNotFoundSendNowIsFalseAndSilent() async {
        let source = FakeAgentSource()
        source.failQueueCalls(with: ProtocolError(code: .notFound, message: "gone"))
        let (session, _) = await makeSession(source, queue: Self.queue("a"))
        #expect(await session.sendNow("a") == false)
        #expect(session.failure == nil)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func otherErrorsSetFailure() async {
        let source = FakeAgentSource()
        source.failQueueCalls(with: ProtocolError(code: .invalidRequest, message: "nope"))
        let (session, _) = await makeSession(source, queue: Self.queue("a"))
        #expect(await session.takeQueued("a") == nil)
        #expect(session.failure == "nope")
        #expect(await session.sendNow("a") == false)
        #expect(session.failure == "nope")
        await session.cancelQueued("a")
        #expect(session.failure == "nope")
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutAConnectionTakeFails() async {
        let session = AgentSession(agent: Self.agent, source: { nil })
        #expect(await session.takeQueued("a") == nil)
        #expect(session.failure == NotConnected.text(.queue))
        #expect(await session.sendNow("a") == false)
    }
}
