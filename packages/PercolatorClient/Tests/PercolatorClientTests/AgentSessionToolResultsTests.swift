import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// `AgentSession.loadToolResults` (#1704): results a window left out, fetched for the rows that show them.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSessionToolResultsTests {
    typealias Fixtures = AgentSessionTests

    static func result(_ id: String, _ content: String = "out") -> ToolResult {
        ToolResult(toolUseID: id, content: content, isError: false, truncated: false)
    }

    static func window(leavingOut ids: [String], whole: [ToolResult] = []) -> ConversationSnapshot {
        var snapshot = Fixtures.window(["u0"], from: 0, hasMore: false)
        for id in ids { snapshot.conversation.toolResults[id] = result(id).markedLeftOut }
        for result in whole { snapshot.conversation.toolResults[result.toolUseID] = result }
        return snapshot
    }

    func live(_ source: FakeAgentSource, _ snapshot: ConversationSnapshot) async -> (AgentSession, AsyncStream<AgentStreamEvent>.Continuation) {
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(snapshot, stream))
        let session = AgentSessionChangesTests().makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        return (session, feed)
    }

    @Test func leftOutResultsAreFetchedAndOnlyTheirRowsChange() async {
        let source = FakeAgentSource()
        let (session, _) = await live(source, Self.window(leavingOut: ["a", "b"], whole: [Self.result("c")]))
        source.enqueueResults(.success(AgentToolResults(results: [Self.result("a")], remaining: ["b"])))
        source.enqueueResults(.success(AgentToolResults(results: [Self.result("b")])))
        let before = session.conversationRevision
        await session.loadToolResults(["a", "b", "c", "unknown"])?.value
        #expect(source.recorded.resultIDs == [["a", "b"], ["b"]], "a whole or unknown one isn't asked for")
        #expect(session.conversation.toolResults["a"] == Self.result("a") && session.conversation.toolResults["b"] == Self.result("b"))
        #expect(session.conversationChanges(since: before) == ConversationChanges(toolIDs: ["a", "b"]))
        #expect(session.loadToolResults(["a", "b"]) == nil)
        await session.stop()
    }

    @Test func aResultUnderWayIsNotAskedForTwice() async {
        let source = FakeAgentSource()
        let (session, _) = await live(source, Self.window(leavingOut: ["a", "b"]))
        source.holdResults(true)
        let first = session.loadToolResults(["a"])
        #expect(session.loadToolResults(["a"]) == nil)
        source.enqueueResults(.success(AgentToolResults(results: [Self.result("a")])))
        source.holdResults(false)
        await first?.value
        #expect(source.recorded.resultIDs == [["a"]])
        await session.stop()
    }

    @Test func aFailureIsMarkedAndOnlyARetryAsksAgain() async {
        let source = FakeAgentSource()
        let (session, _) = await live(source, Self.window(leavingOut: ["a"]))
        source.enqueueResults(.failure(ProtocolError(code: .internalError, message: "no")))
        await session.loadToolResults(["a"])?.value
        #expect(session.conversation.toolResults["a"]?.loadProblem == .failed)
        #expect(session.failure == nil, "said on the step, not over the composer")
        #expect(session.loadToolResults(["a"]) == nil)

        source.enqueueResults(.success(AgentToolResults(results: [Self.result("a")])))
        let retry = session.loadToolResults(["a"], retrying: true)
        #expect(session.conversation.toolResults["a"]?.loadProblem == nil, "loading again")
        await retry?.value
        #expect(session.conversation.toolResults["a"] == Self.result("a"))
        await session.stop()
    }

    @Test func aResultNoLongerStoredSaysSoForGood() async {
        let source = FakeAgentSource()
        let (session, _) = await live(source, Self.window(leavingOut: ["a", "b"]))
        source.enqueueResults(.success(AgentToolResults(results: [Self.result("b")])))
        await session.loadToolResults(["a", "b"])?.value
        #expect(session.conversation.toolResults["a"]?.loadProblem == .gone)
        #expect(session.conversation.toolResults["b"] == Self.result("b"))
        #expect(session.loadToolResults(["a"], retrying: true) == nil)
        await session.stop()
    }

    /// An answer that never gets anywhere ends as a failure, not a loop.
    @Test func anAnswerWithNothingButTheRestFails() async {
        let source = FakeAgentSource()
        let (session, _) = await live(source, Self.window(leavingOut: ["a"]))
        source.enqueueResults(.success(AgentToolResults(results: [], remaining: ["a"])))
        await session.loadToolResults(["a"])?.value
        #expect(source.recorded.resultIDs.count == 1)
        #expect(session.conversation.toolResults["a"]?.loadProblem == .failed)
        await session.stop()
    }

    @Test func outputThatArrivesLiveWinsOverTheFetchedOne() async {
        let source = FakeAgentSource()
        let (session, feed) = await live(source, Self.window(leavingOut: ["a"]))
        source.holdResults(true)
        let load = session.loadToolResults(["a"])
        feed.yield(Fixtures.event(2, .toolResult(Self.result("a", "live"))))
        await waitUntil { session.conversation.toolResults["a"]?.content == "live" }
        source.enqueueResults(.success(AgentToolResults(results: [Self.result("a", "stored")])))
        source.holdResults(false)
        await load?.value
        #expect(session.conversation.toolResults["a"]?.content == "live")
        await session.stop()
    }

    /// A reconnect keeps what was fetched; what was under way can be asked for again, and the old request's failure
    /// doesn't mark the new window.
    @Test func aReconnectKeepsFetchedResultsAndAsksAgainForTheRest() async {
        let source = FakeAgentSource()
        let (session, feed) = await live(source, Self.window(leavingOut: ["a", "b"]))
        source.enqueueResults(.success(AgentToolResults(results: [Self.result("a")])))
        await session.loadToolResults(["a"])?.value
        source.holdResults(true)
        let lost = session.loadToolResults(["b"])
        await waitUntil { source.recorded.resultIDs.count == 2 }

        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.window(leavingOut: ["a", "b"]), stream))
        let revision = session.conversationRevision
        feed.finish()
        await waitUntil { source.follows == 2 && session.phase == .live && session.conversationRevision > revision }
        #expect(session.conversation.toolResults["a"] == Self.result("a"))

        source.enqueueResults(.failure(ClientError.connectionClosed))
        source.enqueueResults(.success(AgentToolResults(results: [Self.result("b")])))
        source.holdResults(false)
        await lost?.value
        #expect(session.conversation.toolResults["b"]?.loadProblem == nil)
        await session.loadToolResults(["b"])?.value
        #expect(session.conversation.toolResults["b"] == Self.result("b"))
        await session.stop()
    }
}
