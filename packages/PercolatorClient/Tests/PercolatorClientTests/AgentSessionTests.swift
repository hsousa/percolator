import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@MainActor @Suite struct AgentSessionTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")

    static func snapshot(seq: UInt64, items: [ConversationItem] = []) -> ConversationSnapshot {
        ConversationSnapshot(agentID: agent, conversation: Conversation(items: items), seq: seq)
    }
    static func event(_ seq: UInt64, _ event: AgentEvent) -> AgentStreamEvent {
        AgentStreamEvent(agentID: agent, seq: seq, event: event)
    }
    static func user(_ id: String, _ text: String) -> AgentEvent { .userMessage(UserMessage(id: id, text: text, parentToolUseID: nil)) }
    static func delta(_ text: String) -> AgentEvent { .blockDelta(BlockDelta(messageID: "m", index: 0, kind: .text, text: text)) }

    func makeSession(_ source: FakeAgentSource, flush: Duration = .zero) -> AgentSession {
        AgentSession(agent: Self.agent, source: { source }, flushInterval: flush, backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1)))
    }

    @Test(.timeLimit(.minutes(1)))
    func appliesTheSnapshotThenFoldsLaterEvents() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1, items: [.user(UserMessage(id: "u0", text: "hi", parentToolUseID: nil))]), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(session.conversation.items.count == 1)
        feed.yield(Self.event(2, Self.user("u1", "again")))
        await waitUntil { session.conversation.items.count == 2 }
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func resubscribesFromAFreshSnapshotWhenTheStreamEnds() async {
        let source = FakeAgentSource()
        let (first, firstFeed) = FakeAgentSource.makeStream()
        let (second, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1), first))
        source.enqueue(.stream(Self.snapshot(seq: 9, items: [.user(UserMessage(id: "u", text: "later", parentToolUseID: nil))]), second))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        firstFeed.finish()
        await waitUntil { session.conversation.items.count == 1 && session.phase == .live }
        #expect(source.follows == 2)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func retriesAfterAFailedSubscribe() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.failure(ClientError.connectionClosed))
        source.enqueue(.stream(Self.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(source.follows == 2)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func deltasAreCoalescedButOtherEventsPublishAtOnce() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1), stream))
        // A flush timer that never fires: only a non-delta event can publish.
        let session = AgentSession(agent: Self.agent, source: { source }, flushInterval: .seconds(3600), sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        session.start()
        await waitUntil { session.phase == .live }
        feed.yield(Self.event(2, .messageStarted(MessageStart(messageID: "m", parentToolUseID: nil))))
        await waitUntil { session.conversation.items.count == 1 }
        feed.yield(Self.event(3, .blockStarted(BlockStart(messageID: "m", index: 0, block: .text("")))))
        feed.yield(Self.event(4, Self.delta("hel")))
        feed.yield(Self.event(5, Self.delta("lo")))
        feed.yield(Self.event(6, Self.user("u", "done")))
        await waitUntil { session.conversation.items.count == 2 }
        guard case let .assistant(message) = session.conversation.items[0] else { Issue.record("not assistant"); return }
        #expect(message.blocks == [.text("hello")])
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func sendReportsFailureWithoutClearingTheConversation() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(await session.send("go") == true)
        #expect(source.recorded.prompts == ["go"])
        source.failSends(with: ProtocolError(code: .notFound, message: "No such agent"))
        #expect(await session.send("again") == false)
        #expect(session.failure != nil)
        await session.stop()
    }

    static func request(_ id: String) -> AgentEvent {
        .permissionRequested(PermissionRequest(id: id, toolName: "Bash", toolUseID: nil, input: .null, description: nil, questions: nil))
    }

    @Test(.timeLimit(.minutes(1)))
    func interruptRecordsAndReportsFailure() async {
        let source = FakeAgentSource()
        let session = makeSession(source)
        await session.interrupt()
        #expect(source.recorded.interrupts == 1)
        #expect(session.failure == nil)
        source.failSends(with: ProtocolError(code: .invalidRequest, message: "No turn running"))
        await session.interrupt()
        #expect(session.failure == "No turn running")
    }

    @Test(.timeLimit(.minutes(1)))
    func intentsWithoutAConnectionFail() async {
        let session = AgentSession(agent: Self.agent, source: { nil })
        #expect(await session.send("go") == false)
        #expect(session.failure != nil)
        #expect(await session.respond(to: "r", decision: .allow) == false)
        #expect(session.failure != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondRespondWhileOneIsInFlightIsDropped() async {
        let source = FakeAgentSource()
        let session = makeSession(source)
        source.holdResponds(true)
        let first = Task { await session.respond(to: "r", decision: .allow) }
        await waitUntil { session.respondingTo.contains("r") }
        #expect(await session.respond(to: "r", decision: .allow) == false)
        source.holdResponds(false)
        #expect(await first.value == true)
        #expect(source.recorded.responses == ["r"])
        #expect(session.respondingTo.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func respondingToAnAlreadyAnsweredRequestIsNotAFailure() async {
        let source = FakeAgentSource()
        let session = makeSession(source)
        source.failResponds(with: ProtocolError(code: .notFound, message: "No such request"))
        #expect(await session.respond(to: "r", decision: .allow) == false)
        #expect(session.failure == nil)
        source.failResponds(with: ProtocolError(code: .internalError, message: "boom"))
        #expect(await session.respond(to: "r", decision: .allow) == false)
        #expect(session.failure == "boom")
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownAgentStopsResubscribing() async {
        let source = FakeAgentSource()
        source.enqueue(.failure(ProtocolError(code: .notFound, message: "No such agent")))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .unavailable }
        #expect(session.failure == "No such agent")
        try? await Task.sleep(for: .milliseconds(20))
        #expect(source.follows == 1)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stopUnsubscribes() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        await session.stop()
        #expect(source.recorded.calls == ["follow", "unsubscribe"])
    }

    @Test func activityComesFromTheDaemonsSessionStatus() {
        let exit = AgentExit(reason: .daemonRestart, message: nil, at: .distantPast)
        func session(_ status: SessionStatus) -> Session {
            Session(
                id: SessionID(host: HostID(rawValue: "t"), local: "s"), projectID: ProjectID(host: HostID(rawValue: "t"), local: "p"),
                name: "s", workspace: .root, status: status,
                agents: [Agent(id: Self.agent, claudeSessionID: "c", previousClaudeSessionIDs: [], lastExit: exit)],
                createdAt: .distantPast, lastActivityAt: .distantPast
            )
        }
        #expect(AgentActivity(agent: Self.agent, in: session(.running)).isTurnActive)
        #expect(AgentActivity(agent: Self.agent, in: session(.waiting)).isTurnActive)
        #expect(AgentActivity(agent: Self.agent, in: session(.idle)) == AgentActivity(isTurnActive: false, lastExit: exit))
        #expect(AgentActivity(agent: Self.agent, in: session(.stopped)).lastExit == exit)
        #expect(AgentActivity(agent: AgentID(host: HostID(rawValue: "t"), local: "other"), in: session(.running)) == AgentActivity())
        #expect(AgentActivity(agent: Self.agent, in: nil) == AgentActivity())
    }

    @Test func conversationHelpersIgnoreUnrecognizedOutput() {
        var conversation = Conversation()
        #expect(conversation.lastRecognizedItem == nil)
        conversation.apply(Self.user("u", "hi"))
        conversation.apply(.unrecognized(.string("?")))
        #expect(conversation.lastRecognizedItem?.offset == 0)
        #expect(conversation.lastPrompt == "hi")
        conversation.apply(Self.request("r"))
        #expect(conversation.isWaiting)
    }
}
