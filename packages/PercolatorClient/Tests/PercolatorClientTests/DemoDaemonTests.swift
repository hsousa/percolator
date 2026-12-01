import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient
@testable import PercolatorDemo

/// The demo host (#485): a real `DaemonStore` and `DaemonClient` over the stand-in daemon's in-process wire.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DemoDaemonTests {
    private let fixtures = DemoFixtures(host: DemoFixtures.hostID, now: Date(timeIntervalSince1970: 1_000_000))

    private func connected(clock: ManualClock = ManualClock()) async -> DaemonStore {
        let store = DaemonStore(connector: DemoConnector(clock: clock), sleep: { _ in })
        store.start()
        await waitUntil { if case .connected = store.connection { true } else { false } }
        return store
    }

    private func session(_ name: String, in store: DaemonStore) -> Session? { store.sessions.first { $0.id == fixtures.sessionID(name) } }

    @Test func welcomeHasTheMadeUpState() async {
        let store = await connected()
        #expect(store.projects.count == 2)
        #expect(store.sessions.count == 3)
        #expect(session("fix", in: store)?.status == .running)
        #expect(session("theme", in: store)?.status == .waiting)
        #expect(session("theme", in: store)?.agents.first?.pendingRequest?.kind == .approval)
        #expect(session("readme", in: store)?.unread == true)
        #expect(session("fix", in: store)?.terminals.count == 1)
        await store.stop()
    }

    @Test func allowingTheApprovalFinishesTheTurn() async throws {
        let clock = ManualClock()
        let store = await connected(clock: clock)
        let theme = fixtures.sessionID("theme")
        let result = try await store.respondToPending(session: theme, requestID: DemoFixtures.approvalRequestID, decision: .allow)
        #expect(result == .sent)
        await waitUntil { session("theme", in: store)?.status == .running }
        #expect(session("theme", in: store)?.agents.first?.pendingRequest == nil)
        await clock.waitForSleepers()
        clock.advance(by: DemoDaemon.replyDelay)
        await waitUntil { session("theme", in: store)?.status == .idle }
        #expect(session("theme", in: store)?.unread == true)
        await store.stop()
    }

    @Test func aSecondAnswerToTheSameRequestIsStale() async throws {
        let store = await connected()
        let theme = fixtures.sessionID("theme")
        _ = try await store.respondToPending(session: theme, requestID: DemoFixtures.approvalRequestID, decision: .allow)
        do {
            _ = try await store.send(.agentRespond(AgentRespondParams(agentID: fixtures.agentID("theme"), requestID: DemoFixtures.approvalRequestID, decision: .allow)))
            Issue.record("expected a refusal")
        } catch {
            #expect((error as? ProtocolError)?.code == .notFound)
        }
        await store.stop()
    }

    @Test func focusingAFinishedSessionMarksItSeen() async throws {
        let store = await connected()
        let readme = fixtures.sessionID("readme")
        let seen = try await store.markSeen(readme)
        #expect(seen.unread == false)
        await waitUntil { session("readme", in: store)?.unread == false }
        await store.stop()
    }

    @Test func showingASessionMarksItSeen() async {
        let store = await connected()
        store.setVisibleSessions([fixtures.sessionID("readme")])
        await waitUntil { session("readme", in: store)?.unread == false }
        await store.stop()
    }

    @Test func aSentMessageGetsTheCannedReply() async throws {
        let clock = ManualClock()
        let store = await connected(clock: clock)
        let agent = fixtures.agentID("readme")
        let client = try #require(store.client)
        let (_, events) = try await client.subscribe(agent: agent)
        try await client.prompt("hello", to: agent)
        await clock.waitForSleepers()
        clock.advance(by: DemoDaemon.replyDelay)
        var texts: [String] = []
        for await streamed in events {
            if case .assistantBlocks(let blocks) = streamed.event { texts += blocks.blocks.compactMap { if case .text(let text) = $0 { text } else { nil } } }
            if case .turnCompleted = streamed.event { break }
        }
        #expect(texts == [DemoFixtures.cannedReply])
        await store.stop()
    }

    @Test func whatWouldChangeARealMacIsRefused() async {
        let store = await connected()
        do {
            _ = try await store.send(.projectAdd(ProjectAddParams(path: "/tmp/x")))
            Issue.record("expected a refusal")
        } catch {
            #expect(error.isDemoRefusal)
        }
        #expect(ProtocolError(code: .invalidRequest, message: "other").isDemoRefusal == false)
        await store.stop()
    }

    @Test func theTerminalReplaysItsScrollbackAndEchoesInput() async throws {
        let store = await connected()
        let client = try #require(store.client)
        let terminal = fixtures.fixTerminal.id
        let (subscription, events) = try await client.subscribe(terminal: terminal)
        let expected = Data(DemoFixtures.scrollback.joined().utf8)
        #expect(subscription.replayEnd == UInt64(expected.count))
        var received = Data()
        var iterator = events.makeAsyncIterator()
        while received.count < expected.count, let event = await iterator.next() {
            if case .output(let bytes) = event { received += bytes }
        }
        #expect(received == expected)
        try await client.sendInput(Data("ls\r".utf8), to: terminal)
        var echoed = Data()
        while echoed.count < DemoFixtures.echoLine.utf8.count, let event = await iterator.next() {
            if case .output(let bytes) = event { echoed += bytes }
        }
        #expect(String(decoding: echoed, as: UTF8.self) == DemoFixtures.echoLine)
        await store.stop()
    }

    @Test func denyingTheApprovalEndsTheTurnWithoutBuilding() async throws {
        let clock = ManualClock()
        let store = await connected(clock: clock)
        let result = try await store.respondToPending(session: fixtures.sessionID("theme"), requestID: DemoFixtures.approvalRequestID, decision: .deny(message: nil))
        #expect(result == .sent)
        await clock.waitForSleepers()
        clock.advance(by: DemoDaemon.replyDelay)
        await waitUntil { session("theme", in: store)?.status == .idle }
        #expect(session("theme", in: store)?.agents.first?.turn == nil)
        await store.stop()
    }

    @Test func unknownAgentsAndTerminalsAreNotFound() async throws {
        let store = await connected()
        let client = try #require(store.client)
        let missingAgent = AgentID(host: DemoFixtures.hostID, local: "nobody")
        let missingTerminal = TerminalID(host: DemoFixtures.hostID, local: "nothing")
        do { _ = try await client.subscribe(agent: missingAgent); Issue.record("expected notFound") } catch {
            #expect((error as? ProtocolError)?.code == .notFound)
        }
        do { _ = try await client.subscribe(terminal: missingTerminal); Issue.record("expected notFound") } catch {
            #expect((error as? ProtocolError)?.code == .notFound)
        }
        await store.stop()
    }

    @Test func unsubscribingAndResizingAreAccepted() async throws {
        let store = await connected()
        let client = try #require(store.client)
        _ = try await client.subscribe(agent: fixtures.agentID("fix"))
        try await client.unsubscribe(agent: fixtures.agentID("fix"))
        _ = try await client.subscribe(terminal: fixtures.fixTerminal.id)
        try await client.resizeTerminal(fixtures.fixTerminal.id, cols: 100, rows: 30)
        try await client.unsubscribe(terminal: fixtures.fixTerminal.id)
        #expect(await store.client?.checkAlive() == true)
        await store.stop()
    }

    @Test func aPromptWhileAnApprovalIsPendingIsAnsweredAndTheCardStays() async throws {
        let clock = ManualClock()
        let store = await connected(clock: clock)
        let client = try #require(store.client)
        let agent = fixtures.agentID("theme")
        let (_, events) = try await client.subscribe(agent: agent)
        try await client.prompt("hi", to: agent)
        await clock.waitForSleepers()
        clock.advance(by: DemoDaemon.replyDelay)
        for await streamed in events {
            if case .assistantBlocks = streamed.event { break }
        }
        #expect(session("theme", in: store)?.status == .waiting)
        #expect(session("theme", in: store)?.agents.first?.pendingRequest?.requestID == DemoFixtures.approvalRequestID)
        await store.stop()
    }

    @Test func twoQuickPromptsEndOneTurn() async throws {
        let clock = ManualClock()
        let store = await connected(clock: clock)
        let client = try #require(store.client)
        let agent = fixtures.agentID("readme")
        let (before, events) = try await client.subscribe(agent: agent)
        let finished = before.conversation.items.filter { if case .turnResult = $0 { true } else { false } }.count
        try await client.prompt("one", to: agent)
        try await client.prompt("two", to: agent)
        await clock.waitForSleepers()
        clock.advance(by: DemoDaemon.replyDelay)
        for await streamed in events {
            if case .turnCompleted = streamed.event { break }
        }
        await waitUntil { session("readme", in: store)?.status == .idle }
        let (after, _) = try await client.subscribe(agent: agent)
        let now = after.conversation.items.filter { if case .turnResult = $0 { true } else { false } }.count
        #expect(now == finished + 1)
        await store.stop()
    }

    @Test func closingTheStoreStopsTheDaemon() async {
        let store = await connected()
        await store.stop()
        #expect(store.client == nil)
    }
}
