import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The structured notes (#1644) ride the ordinary prompt path to the sent message, whichever way it goes.
@Suite(.timeLimit(.minutes(1))) struct BrowserNotesPromptPathTests {
    typealias Rig = MidTurnDeliveryTests.Rig
    static let notes = PromptNotes(message: "fix these", notes: [PromptNote(id: "n", text: "make it red", target: .unknown("x"))])

    private func send(_ rig: Rig, _ delivery: PromptDelivery? = nil) async throws {
        try await rig.f.manager.prompt(
            AgentPromptParams(agentID: rig.agent, text: "the prompt", delivery: delivery), origin: nil, next: nil, notes: Self.notes)
    }

    @Test func aNewTurnsMessageCarriesThem() async throws {
        let rig = try await Rig.make(MidTurnDeliveryTests.running(["#hang"]))
        try await send(rig)
        #expect(await waitFor { await rig.messages().first?.notes == Self.notes })
        #expect(await rig.messages().first?.text == "the prompt")
        await rig.finish()
    }

    @Test func aMessageIntoTheRunningTurnCarriesThem() async throws {
        let rig = try await Rig.make(MidTurnDeliveryTests.running(["#await", MidTurnDeliveryTests.started, "#hang"]))
        try await rig.startTurn()
        try await send(rig, .now)
        #expect(await waitFor { await rig.messages().last?.midTurn == true })
        #expect(await rig.messages().last?.notes == Self.notes)
        await rig.finish()
    }

    /// Queued, stored, and then sent when the turn ends.
    @Test func aQueuedMessageKeepsThemAndCantBeEdited() async throws {
        let rig = try await Rig.make(MidTurnDeliveryTests.running([
            "#waitfile end", FakeLine.toolResult(toolUseID: "t1", content: "ok"), FakeLine.result("one"), "#await", FakeLine.result("two"),
        ]))
        try await rig.startTurn()
        try await send(rig, .afterTurn)
        #expect(await rig.queue().items.map(\.notes) == [Self.notes])
        #expect(rig.stored().items.map(\.notes) == [Self.notes])
        let target = try await rig.target("the prompt")
        do {
            _ = try await rig.f.manager.queueTake(target)
            Issue.record("taken")
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest)
        }
        #expect(await rig.queue().items.count == 1)
        try rig.f.fake.touch("end")
        #expect(await waitFor { await rig.messages().last?.notes == Self.notes })
        #expect(await rig.queue().isEmpty)
        await rig.finish()
    }

    /// They answer nothing the agent asked: the request stays, and they go after the turn.
    @Test func notesWaitBehindAPendingRequestAndNeverDeclineIt() async throws {
        let rig = try await Rig.make([
            MidTurnDeliveryTests.capable, "#await", FakeLine.initialize(), FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "make"),
            "#touch running", "#hang",
        ])
        try await rig.startTurn()
        #expect(await waitFor { await rig.f.agents.hasPendingRequest(rig.agent) })
        try await send(rig, .now)
        #expect(await rig.queue().items.map(\.isDelivered) == [false])
        #expect(rig.sent() == ["one"])
        #expect(await rig.f.agents.hasPendingRequest(rig.agent))
        #expect(rig.requests("interrupt") == 0)
        await rig.finish()
    }

    @Test func aQueuedMessageCanBeCancelled() async throws {
        let rig = try await Rig.make(MidTurnDeliveryTests.running(["#hang"]))
        try await rig.startTurn()
        try await send(rig, .afterTurn)
        try await rig.f.manager.queueCancel(try await rig.target("the prompt"))
        #expect(await rig.queue().isEmpty)
        await rig.finish()
    }
}
