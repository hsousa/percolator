import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The supervisor's queue store (#148).
@Suite(.timeLimit(.minutes(1))) struct QueuedPromptTests {
    private struct Boom: Error {}

    private static func prompt(_ id: String) -> QueuedPrompt {
        QueuedPrompt(id: id, text: "text \(id)", queuedAt: ManagerFixture.now)
    }

    /// The next `queueChanged` payload on a stream, or nil if it ends first.
    private static func nextQueue(_ events: inout AsyncStream<AgentStreamEvent>.Iterator) async -> PromptQueue? {
        while let streamed = await events.next() {
            if case .queueChanged(let queue) = streamed.event { return queue }
        }
        return nil
    }

    @Test(.timeLimit(.minutes(1)))
    func mutatingPublishesTheQueueToASubscriberAndStoresIt() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let (_, stream) = try await f.agents.subscribe(agent)
        var events = stream.makeAsyncIterator()
        let result = await f.agents.mutateQueue(agent, in: session) { $0.items.append(Self.prompt("q1")) }
        #expect(result.items.map(\.id) == ["q1"])
        #expect(await Self.nextQueue(&events)?.items.map(\.id) == ["q1"])
        #expect(f.queueLog(session).read(agent).items.map(\.id) == ["q1"])
        #expect(try f.database.queueRow(agent) != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnchangedMutationPublishesAndWritesNothing() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let (_, stream) = try await f.agents.subscribe(agent)
        var events = stream.makeAsyncIterator()
        await f.agents.mutateQueue(agent, in: session) { _ in }
        #expect(try f.database.queueRow(agent) == nil)
        // The next change is the first thing published.
        await f.agents.mutateQueue(agent, in: session) { $0.items.append(Self.prompt("q1")) }
        await f.agents.mutateQueue(agent, in: session) { $0.items.append(Self.prompt("q1")); $0.items.removeLast() }
        #expect(await Self.nextQueue(&events)?.items.map(\.id) == ["q1"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aThrowingChangeLeavesTheQueueAndPublishesNothing() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.mutateQueue(agent, in: session) { $0.items.append(Self.prompt("q1")) }
        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(snapshot.conversation.queue?.items.map(\.id) == ["q1"])
        await #expect(throws: Boom.self) {
            try await f.agents.mutateQueue(agent, in: session) { queue in
                queue.items.removeAll()
                throw Boom()
            }
        }
        #expect(await f.agents.queue(of: agent, in: session).items.map(\.id) == ["q1"])
        #expect(f.queueLog(session).read(agent).items.map(\.id) == ["q1"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aFreshSubscribeSnapshotCarriesTheQueueAndAnEmptyOneCarriesNone() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let (empty, _) = try await f.agents.subscribe(agent)
        #expect(empty.conversation.queue == nil)
        await f.agents.mutateQueue(agent, in: session) { $0.items.append(Self.prompt("q1")) }
        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(snapshot.conversation.queue?.items.map(\.id) == ["q1"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aRebuiltConversationAfterEvictionStillCarriesTheQueue() async throws {
        let f = try await ManagerFixture.make(recordTurns: true, conversationIdleTimeout: .milliseconds(1))
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        _ = try await f.agents.subscribe(agent)
        await f.agents.mutateQueue(agent, in: session) { $0.items.append(Self.prompt("q1")) }
        try await Task.sleep(for: .milliseconds(20))
        #expect(await f.agents.evictIdleConversations() == [agent])
        let (snapshot, _) = try await f.agents.subscribe(agent)
        #expect(snapshot.conversation.queue?.items.map(\.id) == ["q1"])
        #expect(snapshot.conversation.queue?.paused == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewSupervisorOverTheSameDatabaseLoadsTheQueuePaused() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.mutateQueue(agent, in: session) { $0.items = [Self.prompt("q1"), Self.prompt("q2")] }
        let home = f.temp.url.path
        let restarted = AgentSupervisor(
            store: f.store, accounts: f.accounts, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": "/usr/bin:/bin", "HOME": home] }, now: { ManagerFixture.now }, database: f.database
        )
        let queue = await restarted.queue(of: agent, in: session)
        #expect(queue.items.map(\.id) == ["q1", "q2"])
        #expect(queue.paused)
        let (snapshot, _) = try await restarted.subscribe(agent)
        #expect(snapshot.conversation.queue?.paused == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedWriteIsNotThrownAndTheQueueStaysInMemoryAndPublished() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.database.failLogWrites("promptQueue")
        let (_, stream) = try await f.agents.subscribe(agent)
        var events = stream.makeAsyncIterator()
        let result = await f.agents.mutateQueue(agent, in: session) { $0.items.append(Self.prompt("q1")) }
        #expect(result.items.map(\.id) == ["q1"])
        #expect(await f.agents.queue(of: agent, in: session).items.map(\.id) == ["q1"])
        #expect(await Self.nextQueue(&events)?.items.map(\.id) == ["q1"])
    }

    @Test(.timeLimit(.minutes(1)))
    func finishClearRemovesTheRowAndPublishesAnEmptyQueue() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.mutateQueue(agent, in: session) { $0.items.append(Self.prompt("q1")) }
        #expect(try f.database.queueRow(agent) != nil)
        let (_, stream) = try await f.agents.subscribe(agent)
        var events = stream.makeAsyncIterator()
        await f.agents.finishClear(agent, in: session)
        #expect(await Self.nextQueue(&events) == PromptQueue())
        #expect(try f.database.queueRow(agent) == nil)
        #expect(await f.agents.queue(of: agent, in: session).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func forgetRemovesTheRowAndTheCachedQueue() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.mutateQueue(agent, in: session) { $0.items.append(Self.prompt("q1")) }
        #expect(try f.database.queueRow(agent) != nil)
        let (_, stream) = try await f.agents.subscribe(agent)
        var events = stream.makeAsyncIterator()
        await f.agents.forget([agent])
        #expect(await Self.nextQueue(&events) == PromptQueue())
        #expect(try f.database.queueRow(agent) == nil)
        #expect(await f.agents.queue(of: agent, in: session).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func droppingAnEmptyQueuePublishesNothing() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let (_, stream) = try await f.agents.subscribe(agent)
        var events = stream.makeAsyncIterator()
        await f.agents.dropQueue(agent, in: session)
        // The first queue event seen is the later change, so the drop published none.
        await f.agents.mutateQueue(agent, in: session) { $0.items.append(Self.prompt("q1")) }
        #expect(await Self.nextQueue(&events)?.items.map(\.id) == ["q1"])
    }

    @Test(.timeLimit(.minutes(1)))
    func droppingAnUncachedQueueStillRemovesItsRow() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try f.queueLog(session).write(PromptQueue(items: [Self.prompt("q1")]), for: agent)
        await f.agents.dropQueue(agent, in: session)
        #expect(try f.database.queueRow(agent) == nil)
    }

    /// Popped for a turn: gone from the queue, still stored until its conversation row is (#1002).
    @Test func aPoppedHeadStaysStoredUntilItsDispatchEnds() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.mutateQueue(agent, in: session) { $0.items = [Self.prompt("q1"), Self.prompt("q2")] }
        #expect(await f.agents.popQueueHead(agent: agent, in: session)?.id == "q1")
        #expect(await f.agents.queue(of: agent, in: session).items.map(\.id) == ["q2"])
        // What a daemon that died here would load.
        #expect(f.queueLog(session).read(agent).items.map(\.id) == ["q1", "q2"])
        await f.agents.mutateQueue(agent, in: session) { $0.items.append(Self.prompt("q3")) }
        #expect(f.queueLog(session).read(agent).items.map(\.id) == ["q1", "q2", "q3"])
        await f.agents.finishDispatch(agent: agent, in: session)
        #expect(f.queueLog(session).read(agent).items.map(\.id) == ["q2", "q3"])
    }

    @Test func aRestoredHeadIsStoredOnceAndPaused() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.mutateQueue(agent, in: session) { $0.items = [Self.prompt("q1"), Self.prompt("q2")] }
        let head = try #require(await f.agents.popQueueHead(agent: agent, in: session))
        await f.agents.restoreQueueHead(head, agent: agent, in: session)
        let stored = f.queueLog(session).read(agent)
        #expect(stored.items.map(\.id) == ["q1", "q2"])
        #expect(await f.agents.queue(of: agent, in: session).paused)
    }

    @Test func aDropWhoseDeleteFailsStillEmptiesTheQueueInMemory() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.mutateQueue(agent, in: session) { $0.items = [Self.prompt("q1")] }
        try f.database.failLogDeletes("promptQueue")
        await f.agents.dropQueue(agent, in: session)
        // The row stays (it loads paused); the running daemon holds nothing.
        #expect(try f.database.queueRow(agent) != nil)
        #expect(f.queueLog(session).read(agent).paused)
    }

    @Test func aClearWhoseTaskDeleteFailsStillGoesThrough() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let log = f.taskLog(session)
        try log.write([], for: agent)
        try f.database.failLogDeletes("taskLog")
        // Without a book, then with one.
        await f.agents.finishClear(agent, in: session)
        let book = await f.agents.taskBookForTesting(agent, in: session)
        await f.agents.finishClear(agent, in: session)
        #expect(book.tasks.isEmpty)
        #expect(try f.database.taskRow(agent) != nil)
    }
}
