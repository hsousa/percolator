import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSessionTaskTests {
    @MainActor final class Connected { var value = true }

    static let agent = AgentSessionTests.agent

    static func task(_ id: String, start: TimeInterval = 100, status: AgentTask.Status = .running) -> AgentTask {
        AgentTask(id: id, runID: "r", kind: .command, title: id, status: status, startedAt: Date(timeIntervalSince1970: start))
    }

    static func snapshot(_ tasks: [AgentTask]) -> ConversationSnapshot {
        ConversationSnapshot(agentID: agent, conversation: Conversation(tasks: tasks), seq: 1)
    }

    func makeSession(_ source: FakeAgentSource) -> AgentSession {
        AgentSession(agent: Self.agent, source: { source }, flushInterval: .zero, backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1)))
    }

    @Test(.timeLimit(.minutes(1)))
    func tasksComeFromTheSnapshotAndFollowTaskEvents() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot([Self.task("a")]), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(session.tasks.map(\.id) == ["a"])
        feed.yield(AgentSessionTests.event(2, .taskUpdated(Self.task("b", start: 200))))
        await waitUntil { session.tasks.count == 2 }
        feed.yield(AgentSessionTests.event(3, .taskUpdated(Self.task("a", status: .completed))))
        await waitUntil { session.tasks.first?.status == .completed }
        #expect(session.tasks.map(\.id) == ["a", "b"])
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aResubscribeReplacesTasksWithTheFreshSnapshots() async {
        let source = FakeAgentSource()
        let (first, firstFeed) = FakeAgentSource.makeStream()
        let (second, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot([Self.task("a")]), first))
        source.enqueue(.stream(Self.snapshot([Self.task("a", status: .stopped), Self.task("z", start: 300)]), second))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        firstFeed.finish()
        await waitUntil { session.tasks.count == 2 && session.phase == .live }
        #expect(session.tasks.map(\.status) == [.stopped, .running])
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingATaskSendsOneRequestAndStaysDisabledUntilClaudeReportsIt() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot([Self.task("a")]), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        source.holdStops(true)
        let first = Task { await session.stopTask("a#r") }
        await waitUntil { session.stoppingTasks == ["a#r"] }
        #expect(await session.stopTask("a#r") == false)      // a second click while one is in flight is dropped
        source.holdStops(false)
        #expect(await first.value)
        #expect(source.recorded.stops == ["a"])
        #expect(session.stoppingTasks == ["a#r"])             // accepted, but the task still runs
        feed.yield(AgentSessionTests.event(2, .taskUpdated(Self.task("a", status: .stopped))))
        await waitUntil { session.stoppingTasks.isEmpty }
        #expect(await session.stopTask("a#r") == false)       // finished: nothing to stop
        #expect(source.recorded.stops == ["a"])
        await session.stop()
    }

    /// A sleep that returns at once except for the stop timeout, which waits until `fire()`.
    actor StopClock {
        static let timeout: Duration = .seconds(777)
        private var waiting: CheckedContinuation<Void, any Error>?
        private(set) var sleeping = false

        func sleep(_ duration: Duration) async throws {
            guard duration == Self.timeout else { return }
            sleeping = true
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { waiting = $0 }
            } onCancel: { Task { await self.cancel() } }
        }

        func fire() { waiting?.resume(); waiting = nil }
        private func cancel() { waiting?.resume(throwing: CancellationError()); waiting = nil }
    }

    @Test(.timeLimit(.minutes(1)))
    func aStopMarkExpiresWhenClaudeNeverReportsTheStop() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot([Self.task("a")]), stream))
        let clock = StopClock()
        let session = AgentSession(
            agent: Self.agent, source: { source }, flushInterval: .zero, stopTimeout: StopClock.timeout, sleep: { try await clock.sleep($0) }
        )
        session.start()
        await waitUntil { session.phase == .live }
        #expect(await session.stopTask("a#r"))
        #expect(session.stoppingTasks == ["a#r"])
        while !(await clock.sleeping) { await Task.yield() }
        #expect(session.stoppingTasks == ["a#r"])             // still waiting for Claude
        await clock.fire()
        await waitUntil { session.stoppingTasks.isEmpty }     // Stop is back, and works again
        #expect(await session.stopTask("a#r"))
        #expect(source.recorded.stops == ["a", "a"])
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedStopReenablesTheButtonAndSetsFailure_butNotFoundIsNotAFailure() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot([Self.task("a")]), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        source.failStops(with: ProtocolError(code: .invalidRequest, message: "The agent isn't running"))
        #expect(await session.stopTask("a#r") == false)
        #expect(session.failure == "The agent isn't running")
        #expect(session.stoppingTasks.isEmpty)
        source.failStops(with: ProtocolError(code: .notFound, message: "gone"))
        #expect(await session.stopTask("a#r") == false)
        #expect(session.failure == nil)
        #expect(session.stoppingTasks.isEmpty)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func taskOutputGoesThroughTheSourceAndFailsWithoutAConnection() async throws {
        let source = FakeAgentSource()
        source.enqueueOutput(TaskOutput(text: "hi", nextOffset: 2, running: true, truncated: false))
        let session = makeSession(source)
        #expect(try await session.taskOutput("a", offset: 7) == TaskOutput(text: "hi", nextOffset: 2, running: true, truncated: false))
        #expect(source.recorded.outputOffsets == [7])
        let disconnected = AgentSession(agent: Self.agent, source: { nil })
        await #expect(throws: ClientError.self) { _ = try await disconnected.taskOutput("a", offset: nil) }
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingAnUnknownOrFinishedTaskSendsNothing() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot([Self.task("a", status: .completed)]), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(await session.stopTask("nope#r") == false)
        #expect(await session.stopTask("a#r") == false)
        #expect(source.recorded.stops.isEmpty)
        #expect(session.stoppingTasks.isEmpty)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingWithoutAConnectionFailsAndReenablesTheButton() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot([Self.task("a")]), stream))
        let connected = Connected()
        let session = AgentSession(
            agent: Self.agent, source: { connected.value ? source : nil }, flushInterval: .zero,
            backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1))
        )
        session.start()
        await waitUntil { session.phase == .live }
        connected.value = false
        #expect(await session.stopTask("a#r") == false)
        #expect(session.failure == "Not connected to the daemon.")
        #expect(session.stoppingTasks.isEmpty)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aResubscribeThatShowsTheTaskStoppedClearsItsStoppingMark() async {
        let source = FakeAgentSource()
        let (first, firstFeed) = FakeAgentSource.makeStream()
        let (second, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot([Self.task("a")]), first))
        source.enqueue(.stream(Self.snapshot([Self.task("a", status: .stopped)]), second))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(await session.stopTask("a#r"))
        #expect(session.stoppingTasks == ["a#r"])
        firstFeed.finish()
        await waitUntil { session.tasks.first?.status == .stopped }
        #expect(session.stoppingTasks.isEmpty)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anAgentTheDaemonNoLongerKnowsLeavesNoTasksToStop() async {
        let source = FakeAgentSource()
        source.enqueue(.failure(ProtocolError(code: .notFound, message: "gone")))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .unavailable }
        #expect(session.tasks.isEmpty)
        #expect(await session.stopTask("a#r") == false)
        #expect(source.recorded.stops.isEmpty)
        await session.stop()
    }
}
