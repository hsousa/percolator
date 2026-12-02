import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient
@testable import PercolatorDemo

/// The demo host (#485, #1183: the shared demo world): a real `DaemonStore` and `DaemonClient` over the stand-in daemon's in-process wire.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DemoDaemonTests {
    private let fixtures = DemoFixtures(host: DemoFixtures.hostID, now: Date(timeIntervalSince1970: 1_000_000))

    private func connected(clock: ManualClock = ManualClock()) async -> DaemonStore {
        let store = DaemonStore(connector: DemoConnector(clock: clock), sleep: { _ in })
        store.start()
        await waitUntil { if case .connected = store.connection { true } else { false } }
        return store
    }

    private func session(_ name: String, in store: DaemonStore) -> Session? { store.sessions.first { $0.id == fixtures.sessionID(name) } }

    @Test func welcomeHasTheDemoWorld() async {
        let store = await connected()
        #expect(store.projects.map(\.name) == ["Goose Alarm", "Pigeon Post API", "Plant Therapist", "Sock Ledger", "dotfiles"])
        #expect(store.sessions.count == 9)
        #expect(session("louder-honk", in: store)?.status == .running)
        #expect(session("louder-honk", in: store)?.terminals.count == 1)
        #expect(session("snooze-shame", in: store)?.status == .waiting)
        #expect(session("snooze-shame", in: store)?.agents.first?.pendingRequest?.detail == "Push snooze-shame to origin")
        #expect(session("snooze-shame", in: store)?.parentID == fixtures.sessionID("louder-honk"))
        #expect(session("pigeon-limits", in: store)?.agents.first?.pendingRequest?.kind == .question)
        #expect(session("Plant Therapist", in: store)?.unread == true)
        let groups = store.sidebar.entries.compactMap { if case .group(let group) = $0 { group.name } else { nil } }
        #expect(groups == ["Definitely Shipping in 2027", "Side Quests"])
        #expect(store.projects.first?.settings?.effectiveTint == "#E8590C")
        await store.stop()
    }

    @Test func answeringTheQuestionFinishesTheTurnWithTheAnswer() async throws {
        let clock = ManualClock()
        let store = await connected(clock: clock)
        let agent = fixtures.agentID("pigeon-limits")
        let client = try #require(store.client)
        let (_, events) = try await client.subscribe(agent: agent)
        let answer = QuestionAnswer(question: "When a pigeon gets lost, should the delivery be refunded or retried with a new pigeon?", answer: "Refund")
        let result = try await store.respondToPending(session: fixtures.sessionID("pigeon-limits"), requestID: fixtures.requestID("pigeon-limits"), decision: .answers([answer]))
        #expect(result == .sent)
        await clock.waitForSleepers()
        clock.advance(by: DemoDaemon.replyDelay)
        var resolution: PermissionResolution.Outcome?
        var texts: [String] = []
        for await streamed in events {
            if case .permissionResolved(let resolved) = streamed.event { resolution = resolved.outcome }
            if case .assistantBlocks(let blocks) = streamed.event { texts += blocks.blocks.compactMap { if case .text(let text) = $0 { text } else { nil } } }
            if case .turnCompleted = streamed.event { break }
        }
        #expect(resolution == .answered)
        #expect(texts.count == 1 && texts[0].contains("Refund"))
        await waitUntil { session("pigeon-limits", in: store)?.status == .idle }
        await store.stop()
    }

    private func streamedTexts(_ events: AsyncStream<AgentStreamEvent>) async -> (texts: [String], results: [ToolResult], subtype: String?) {
        var texts: [String] = []
        var results: [ToolResult] = []
        for await streamed in events {
            if case .assistantBlocks(let blocks) = streamed.event { texts += blocks.blocks.compactMap { if case .text(let text) = $0 { text } else { nil } } }
            if case .toolResult(let result) = streamed.event { results.append(result) }
            if case .turnCompleted(let result) = streamed.event { return (texts, results, result.subtype) }
        }
        return (texts, results, nil)
    }

    @Test func aPromptToTheMidTurnAgentFinishesItsOpenStepFirst() async throws {
        let clock = ManualClock()
        let store = await connected(clock: clock)
        let agent = fixtures.agentID("louder-honk")
        let client = try #require(store.client)
        let (_, events) = try await client.subscribe(agent: agent)
        try await client.prompt("hi", to: agent)
        await clock.waitForSleepers()
        clock.advance(by: DemoDaemon.replyDelay)
        let streamed = await streamedTexts(events)
        #expect(streamed.results.map(\.toolUseID) == [try #require(fixtures.openStep(forSession: "louder-honk")).toolUseID])
        #expect(streamed.results.first?.content.contains("TEST SUCCEEDED") == true)
        #expect(streamed.texts == [DemoFixtures.cannedReply])
        await store.stop()
    }

    @Test func stopEndsTheMidTurnAgentAndIgnoresAnIdleOne() async throws {
        let store = await connected()
        let agent = fixtures.agentID("louder-honk")
        let client = try #require(store.client)
        let (_, events) = try await client.subscribe(agent: agent)
        _ = try await store.send(.agentInterrupt(AgentTarget(agentID: agent)))
        let streamed = await streamedTexts(events)
        #expect(streamed.results.map(\.isError) == [true])
        #expect(streamed.subtype == "error_during_execution")
        await waitUntil { session("louder-honk", in: store)?.status == .idle }
        _ = try await store.send(.agentInterrupt(AgentTarget(agentID: fixtures.agentID("Sock Ledger"))))
        #expect(session("Sock Ledger", in: store)?.status == .idle)
        await store.stop()
    }

    @Test func anAnswerThatDoesNotFitTheRequestIsRefused() async throws {
        let store = await connected()
        for (name, decision) in [("pigeon-limits", PermissionDecision.allow), ("snooze-shame", .answers([QuestionAnswer(question: "q", answer: "a")]))] {
            do {
                _ = try await store.send(.agentRespond(AgentRespondParams(agentID: fixtures.agentID(name), requestID: fixtures.requestID(name), decision: decision)))
                Issue.record("expected a refusal for \(name)")
            } catch {
                #expect((error as? ProtocolError)?.code == .invalidRequest)
            }
            #expect(session(name, in: store)?.status == .waiting)
        }
        await store.stop()
    }

    @Test func allowingAfterAPromptGivesOneReplyThatEndsTheTurn() async throws {
        let clock = ManualClock()
        let store = await connected(clock: clock)
        let agent = fixtures.agentID("snooze-shame")
        let client = try #require(store.client)
        let (_, events) = try await client.subscribe(agent: agent)
        try await client.prompt("hi", to: agent)
        _ = try await store.respondToPending(session: fixtures.sessionID("snooze-shame"), requestID: fixtures.requestID("snooze-shame"), decision: .allow)
        await clock.waitForSleepers()
        clock.advance(by: DemoDaemon.replyDelay)
        let streamed = await streamedTexts(events)
        #expect(streamed.texts.count == 1 && streamed.texts[0].contains("went through"))
        await store.stop()
    }

    @Test func requestsNameEveryWaitingSessionOnly() {
        #expect(fixtures.request(forSession: "snooze-shame")?.toolName == "Bash")
        #expect(fixtures.request(forSession: "pigeon-limits")?.questions?.first?.options.count == 2)
        #expect(fixtures.request(forSession: "louder-honk") == nil)
        #expect(fixtures.request(forSession: "Goose Alarm") == nil)
        #expect(fixtures.request(forSession: "nobody") == nil)
    }

    @Test func allowingTheApprovalFinishesTheTurn() async throws {
        let clock = ManualClock()
        let store = await connected(clock: clock)
        let pushing = fixtures.sessionID("snooze-shame")
        let result = try await store.respondToPending(session: pushing, requestID: fixtures.requestID("snooze-shame"), decision: .allow)
        #expect(result == .sent)
        await waitUntil { session("snooze-shame", in: store)?.status == .running }
        #expect(session("snooze-shame", in: store)?.agents.first?.pendingRequest == nil)
        await clock.waitForSleepers()
        clock.advance(by: DemoDaemon.replyDelay)
        await waitUntil { session("snooze-shame", in: store)?.status == .idle }
        #expect(session("snooze-shame", in: store)?.unread == true)
        await store.stop()
    }

    @Test func aSecondAnswerToTheSameRequestIsStale() async throws {
        let store = await connected()
        let pushing = fixtures.sessionID("snooze-shame")
        _ = try await store.respondToPending(session: pushing, requestID: fixtures.requestID("snooze-shame"), decision: .allow)
        do {
            _ = try await store.send(.agentRespond(AgentRespondParams(agentID: fixtures.agentID("snooze-shame"), requestID: fixtures.requestID("snooze-shame"), decision: .allow)))
            Issue.record("expected a refusal")
        } catch {
            #expect((error as? ProtocolError)?.code == .notFound)
        }
        await store.stop()
    }

    @Test func focusingAFinishedSessionMarksItSeen() async throws {
        let store = await connected()
        let plant = fixtures.sessionID("Plant Therapist")
        let seen = try await store.markSeen(plant)
        #expect(seen.unread == false)
        await waitUntil { session("Plant Therapist", in: store)?.unread == false }
        await store.stop()
    }

    @Test func showingASessionMarksItSeen() async {
        let store = await connected()
        store.setVisibleSessions([fixtures.sessionID("Plant Therapist")])
        await waitUntil { session("Plant Therapist", in: store)?.unread == false }
        await store.stop()
    }

    @Test func aSentMessageGetsTheCannedReply() async throws {
        let clock = ManualClock()
        let store = await connected(clock: clock)
        let agent = fixtures.agentID("Plant Therapist")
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
        let terminal = try #require(fixtures.terminalInfo).id
        let (subscription, events) = try await client.subscribe(terminal: terminal)
        let expected = Data(fixtures.scrollback.joined().utf8)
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
        let result = try await store.respondToPending(session: fixtures.sessionID("snooze-shame"), requestID: fixtures.requestID("snooze-shame"), decision: .deny(message: nil))
        #expect(result == .sent)
        await clock.waitForSleepers()
        clock.advance(by: DemoDaemon.replyDelay)
        await waitUntil { session("snooze-shame", in: store)?.status == .idle }
        #expect(session("snooze-shame", in: store)?.agents.first?.turn == nil)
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
        _ = try await client.subscribe(agent: fixtures.agentID("louder-honk"))
        try await client.unsubscribe(agent: fixtures.agentID("louder-honk"))
        _ = try await client.subscribe(terminal: try #require(fixtures.terminalInfo).id)
        try await client.resizeTerminal(try #require(fixtures.terminalInfo).id, cols: 100, rows: 30)
        try await client.unsubscribe(terminal: try #require(fixtures.terminalInfo).id)
        #expect(await store.client?.checkAlive() == true)
        await store.stop()
    }

    @Test func aPromptWhileAnApprovalIsPendingIsAnsweredAndTheCardStays() async throws {
        let clock = ManualClock()
        let store = await connected(clock: clock)
        let client = try #require(store.client)
        let agent = fixtures.agentID("snooze-shame")
        let (_, events) = try await client.subscribe(agent: agent)
        try await client.prompt("hi", to: agent)
        await clock.waitForSleepers()
        clock.advance(by: DemoDaemon.replyDelay)
        for await streamed in events {
            if case .assistantBlocks = streamed.event { break }
        }
        #expect(session("snooze-shame", in: store)?.status == .waiting)
        #expect(session("snooze-shame", in: store)?.agents.first?.pendingRequest?.requestID == fixtures.requestID("snooze-shame"))
        await store.stop()
    }

    @Test func twoQuickPromptsEndOneTurn() async throws {
        let clock = ManualClock()
        let store = await connected(clock: clock)
        let client = try #require(store.client)
        let agent = fixtures.agentID("Plant Therapist")
        let (before, events) = try await client.subscribe(agent: agent)
        let finished = before.conversation.items.filter { if case .turnResult = $0 { true } else { false } }.count
        try await client.prompt("one", to: agent)
        try await client.prompt("two", to: agent)
        await clock.waitForSleepers()
        clock.advance(by: DemoDaemon.replyDelay)
        for await streamed in events {
            if case .turnCompleted = streamed.event { break }
        }
        await waitUntil { session("Plant Therapist", in: store)?.status == .idle }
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
