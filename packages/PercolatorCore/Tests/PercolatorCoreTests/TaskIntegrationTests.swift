import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct TaskIntegrationTests {
    @Test(.timeLimit(.minutes(1)))
    func aClientReadsACommandsOutputAndStopsItThroughClaudesControlRequest() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let output = setup.temp.url.appending(path: "tasks/b1.output")
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "line one\nline two\n".write(to: output, atomically: true, encoding: .utf8)
        let daemon = try await setup.start()
        defer { await daemon.stop() }
        let (client, session) = try await setup.connectWithSession()
        defer { Task { await client.close() } }
        let agent = session.agents[0].id
        try setup.fake.enqueue([
            "#await", FakeLine.initialize(),
            FakeLine.taskStarted(id: "b1", toolUseID: "toolu_1", title: "Sleep"),
            FakeLine.backgroundBash(toolUseID: "toolu_1", taskID: "b1", outputFile: output.path),
            FakeLine.result("started"),
            "#await",
            FakeLine.taskUpdated(id: "b1", status: "killed", endMs: 1_792_000_005_000),
            FakeLine.taskNotification(id: "b1", toolUseID: "toolu_1", status: "stopped", outputFile: output.path),
        ])
        let (snapshot, stream) = try await client.subscribe(agent: agent)
        #expect(snapshot.conversation.tasks.isEmpty)
        var events = stream.makeAsyncIterator()
        try await client.prompt("go", to: agent)

        let started = await events.collect { if case .taskUpdated = $0 { true } else { false } }
        guard case let .taskUpdated(running)? = started.last else { Issue.record("no task event: \(started)"); return }
        #expect(running.id == "b1" && running.status == .running && running.kind == .command)
        // The Bash result carries the output path and is published after it was recorded (the adapter emits the signal first).
        _ = await events.collect { if case let .toolResult(result) = $0 { result.toolUseID == "toolu_1" } else { false } }

        let answer = try await client.taskOutput(agent: agent, taskID: "b1")
        #expect(answer == TaskOutput(text: "line one\nline two\n", nextOffset: 18, running: true, truncated: false))

        try await client.stopTask(agent: agent, taskID: "b1")
        #expect(try await setup.fake.waitForStdinLine(containing: #""subtype":"stop_task""#) != nil)
        let written = setup.fake.stdinLines().count
        let stopped = await events.collect { if case let .taskUpdated(task) = $0 { task.status == .stopped } else { false } }
        guard case let .taskUpdated(done)? = stopped.last else { Issue.record("never stopped"); return }
        #expect(done.status == .stopped)

        // Stopping what already finished is accepted and writes nothing; an unknown task is notFound.
        try await client.stopTask(agent: agent, taskID: "b1")
        #expect(setup.fake.stdinLines().count == written)
        await #expect(throws: ProtocolError.self) { try await client.stopTask(agent: agent, taskID: "nope") }
    }
}
