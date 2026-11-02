import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Conversations for `/clear` and the restart account switch (#122, #140).
extension ManagerFixture {
    /// Runs one finished text turn on `session`'s agent at `agent`, so it has a Claude conversation; returns its Claude session id.
    func answeredTurn(_ session: Session, agent index: Int = 0, steps: [String]? = nil) async throws -> String {
        let agent = session.agents[index].id
        try fake.enqueue(steps ?? FakeLine.textTurn(reply: "Hi"))
        var events = hub.subscribe().makeAsyncIterator()
        try await manager.prompt(AgentPromptParams(agentID: agent, text: "hello"))
        _ = await events.statuses(of: session.id, from: .idle, until: .idle)
        return try #require(await store.session(session.id)?.agents[index].conversationID)
    }

    /// A turn that runs one background command to completion: leaves a turn result in the `TurnLog` and a task in the `TaskLog`.
    static let taskTurn = [
        "#await", FakeLine.initialize(),
        FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
        FakeLine.taskUpdated(id: "b1", status: "completed", endMs: 1_792_000_005_000),
        FakeLine.text("Hi"), FakeLine.result("Hi"),
    ]

    /// The session's project turn and task logs (needs `make(recordTurns: true)` for anything to be written).
    func logs(_ session: Session) -> (turns: TurnLog, tasks: TaskLog) {
        let directory = paths.projectDirectory(session.projectID)
        return (
            TurnLog(directory: directory.appending(path: "turns", directoryHint: .isDirectory)),
            TaskLog(directory: directory.appending(path: "tasks", directoryHint: .isDirectory))
        )
    }
}
