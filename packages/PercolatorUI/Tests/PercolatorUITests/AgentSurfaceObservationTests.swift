import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorUI

/// #638: while a reply streams, only the transcript's parts of an agent surface wake; the surface body (composer, status
/// bar, banners, request cards) reads only `AgentSurfaceFacts`, which a streamed chunk leaves alone.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSurfaceObservationTests {
    typealias Source = IncrementalTranscriptTests.Source
    typealias T = IncrementalTranscriptTests

    final class Wakes: Sendable {
        private let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        func add() { count.withLock { $0 += 1 } }
    }

    static func event(_ seq: UInt64, _ event: AgentEvent) -> AgentStreamEvent {
        AgentStreamEvent(agentID: Source.agent, seq: seq, event: event)
    }

    /// A live session showing the start of a streamed reply.
    func streaming() async -> (AgentSession, Source) {
        let source = Source([.user(UserMessage(id: "u", text: "go", parentToolUseID: nil))])
        let session = AgentSession(agent: Source.agent, source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live })
        source.feed.yield(Self.event(2, T.start("m")))
        source.feed.yield(Self.event(3, T.block("m", 0, .text(""))))
        #expect(await waitUntil { session.conversation.items.count == 2 })
        return (session, source)
    }

    func stream(_ count: Int, into session: AgentSession, _ source: Source, from seq: UInt64 = 4) async {
        for offset in 0 ..< UInt64(count) {
            let before = session.conversationRevision
            source.feed.yield(Self.event(seq + offset, T.delta("m", 0, "x")))
            #expect(await waitUntil { session.conversationRevision > before })
        }
    }

    @Test func aStreamedReplyWakesNoSurfaceFactsReader() async {
        let (session, source) = await streaming()
        let facts = AgentSurfaceFacts(session: session)
        #expect(facts.hasItems)
        #expect(facts.phase == .live)
        let wakes = Wakes()
        withObservationTracking { _ = AgentSurfaceFacts(session: session) } onChange: { wakes.add() }
        let transcript = Wakes()
        withObservationTracking { _ = session.conversation } onChange: { transcript.add() }
        await stream(10, into: session, source)
        #expect(wakes.value == 0)
        #expect(transcript.value == 1)
        await session.stop()
    }

    /// The facts only help if the body reads nothing else that a chunk changes: the one `conversation` read allowed is
    /// inside New Session…'s click closure (read when clicked, never observed by the body).
    @Test func theSurfaceBodyReadsTheConversationOnlyInsideAClickClosure() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/PercolatorUI/Agent/AgentSurfaceView.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let start = try #require(source.firstRange(of: "public var body: some View {"))
        let body = source[start.lowerBound...]
        // With the builders it is made of, which run inside it.
        let end = try #require(body.firstRange(of: "private func bodyFacts()"))
        let text = String(body[..<end.lowerBound])
        #expect(text.contains("AgentSurfaceFacts") || text.contains("bodyFacts()"))
        let reads = text.ranges(of: ".conversation").count
        let allowed = text.ranges(of: "newSessionPrompt(in: session.conversation)").count
        #expect(allowed == 1)
        #expect(reads == allowed, "AgentSurfaceView.body reads session.conversation: a publish would re-run composer and status bar")
        #expect(!text.contains("conversationRevision"))
    }

    @Test func aRequestWakesTheSurfaceFacts() async {
        let (session, source) = await streaming()
        let wakes = Wakes()
        withObservationTracking { _ = AgentSurfaceFacts(session: session) } onChange: { wakes.add() }
        source.feed.yield(Self.event(4, .permissionRequested(
            PermissionRequest(id: "r", toolName: "Bash", toolUseID: nil, input: .null, description: nil, questions: nil)
        )))
        #expect(await waitUntil { AgentSurfaceFacts(session: session).pendingRequests.map(\.id) == ["r"] })
        #expect(wakes.value == 1)
        await session.stop()
    }

    @Test func aStreamedReplyScansNoTodos() async {
        let (session, source) = await streaming()
        let todos = IncrementalTodos()
        _ = todos.placement(for: session)
        let scans = todos.scans
        for offset in 0 ..< UInt64(5) {
            let before = session.conversationRevision
            source.feed.yield(Self.event(4 + offset, T.delta("m", 0, "x")))
            #expect(await waitUntil { session.conversationRevision > before })
            #expect(todos.placement(for: session) == nil)
        }
        #expect(todos.scans == scans)
        await session.stop()
    }
}
