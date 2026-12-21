import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Messages into a running Codex turn (#1512): `turn/steer`, whose answer says the thread has the message.
@Suite(.timeLimit(.minutes(1))) struct CodexDeliveryTests {
    typealias Fixture = CodexDaemonTests.Fixture

    /// A turn at its first command, then `tail`; the prompt is sent and the runner can deliver.
    private static func running(_ tail: [String]) async throws -> (Fixture, Session) {
        let f = try await Fixture.make(recordTurns: true)
        let session = try await f.codexSession()
        let (steps, command) = try CodexDaemonTests.turnCutAtTheCommand(then: tail)
        try f.codex.enqueue(steps)
        try await f.prompt(session, "go")
        #expect(await f.eventually { CodexDaemonTests.hasToolUse(command, in: await f.conversation(session)) })
        #expect(await f.eventually { await f.agents.existingRunner(session.agents[0].id)?.canDeliver == true })
        return (f, session)
    }

    private static func send(_ text: String, _ f: Fixture, _ session: Session) async throws {
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: text, delivery: .now))
    }

    private static func queue(_ f: Fixture, _ session: Session) async -> PromptQueue {
        await f.agents.queue(of: session.agents[0].id, in: session)
    }

    private static func messages(_ f: Fixture, _ session: Session) async -> [UserMessage] {
        await f.conversation(session).items.compactMap { if case .user(let message) = $0 { message } else { nil } }
    }

    private static func finish(_ f: Fixture, _ session: Session) async {
        await f.agents.setTurnSettledHandler(nil)
        await f.agents.stop([session.agents[0].id])
        f.base.temp.remove()
    }

    @Test func aMessageSteersTheRunningTurn() async throws {
        let (f, session) = try await Self.running(["#request turn/steer", #"{"id":@ID:turn/steer@,"result":{"turnId":"x"}}"#, "#hang"])
        try await Self.send("also this", f, session)
        #expect(await f.eventually { await Self.messages(f, session).last?.midTurn == true })
        #expect(await Self.messages(f, session).map(\.text) == ["go", "also this"])
        #expect(await f.eventually { await Self.queue(f, session).isEmpty })
        let steer = try #require(f.codex.stdinMessages().last { $0["method"] == .string("turn/steer") }?["params"])
        #expect(steer["threadId"] == .string(CodexDaemonTests.turnThread))
        #expect(steer["expectedTurnId"] == .string("01a193b7-773d-7982-8e31-c8189ff345f0"))
        #expect(steer["input"]?.arrayValue?.first?["text"] == .string("also this"))
        #expect(!f.codex.sentMethods().contains("turn/interrupt"))
        await Self.finish(f, session)
    }

    /// Codex hasn't named its turn yet: the message waits behind the ones sent before it.
    @Test func aMessageTooEarlyForTheTurnKeepsItsPlace() async throws {
        let f = try await Fixture.make(recordTurns: true)
        let session = try await f.codexSession()
        let steps = try FakeCodex.scenario("turn")
        let start = try #require(steps.firstIndex { $0.hasPrefix("#request turn/start") })
        try f.codex.enqueue(Array(steps[...start]) + ["#hang"])
        try await f.prompt(session, "go")
        #expect(await f.eventually { await f.agents.existingRunner(session.agents[0].id)?.canDeliver == true })
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "first", delivery: .afterTurn))
        try await Self.send("second", f, session)
        #expect(await Self.queue(f, session).items.map(\.text) == ["first", "second"])
        #expect(await Self.queue(f, session).items.map(\.isDelivered) == [false, false])
        await Self.finish(f, session)
    }

    /// The turn ended first: the message waits as a queued one, and the turn's end sends it.
    @Test func aRefusedMessageGoesBackToTheQueue() async throws {
        let (f, session) = try await Self.running([
            "#request turn/steer", #"{"id":@ID:turn/steer@,"error":{"code":-32600,"message":"no active turn to steer"}}"#, "#hang",
        ])
        try await Self.send("also this", f, session)
        #expect(await f.eventually { await Self.queue(f, session).items.first?.isDelivered == false })
        #expect(await Self.queue(f, session).paused == false)
        #expect(await Self.messages(f, session).map(\.text) == ["go"])
        #expect(await f.eventually { await f.agent(session)?.deliversMidTurn == true })
        await Self.finish(f, session)
    }

    @Test func aCodexWithoutTheRequestIsNotAskedAgain() async throws {
        let (f, session) = try await Self.running([
            "#request turn/steer",
            #"{"id":@ID:turn/steer@,"error":{"code":-32600,"message":"Invalid request: unknown variant `turn/steer`, expected one of `initialize`"}}"#, "#hang",
        ])
        try await Self.send("also this", f, session)
        #expect(await f.eventually { await f.agents.existingRunner(session.agents[0].id)?.takesDeliveries == false })
        #expect(await f.eventually { await f.agent(session)?.deliversMidTurn == nil })
        try await Self.send("and this", f, session)
        #expect(await f.eventually { await Self.queue(f, session).items.map(\.isDelivered) == [false, false] })
        #expect(await Self.queue(f, session).items.map(\.text) == ["also this", "and this"])
        #expect(f.codex.sentMethods().count { $0 == "turn/steer" } == 1)
        await Self.finish(f, session)
    }
}
