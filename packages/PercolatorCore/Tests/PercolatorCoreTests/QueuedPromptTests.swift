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

    private func log(_ f: ManagerFixture, _ session: Session) -> PromptQueueLog {
        PromptQueueLog(directory: f.paths.projectDirectory(session.projectID).appending(path: "queue", directoryHint: .isDirectory))
    }

    private func file(_ f: ManagerFixture, _ session: Session) throws -> URL {
        try #require(log(f, session).url(for: session.agents[0].id))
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
        #expect(log(f, session).read(agent).items.map(\.id) == ["q1"])
        #expect(try FileManager.default.fileExists(atPath: file(f, session).path))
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
        #expect(try !FileManager.default.fileExists(atPath: file(f, session).path))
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
        #expect(log(f, session).read(agent).items.map(\.id) == ["q1"])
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
    func aNewSupervisorOverTheSamePathsLoadsTheQueuePaused() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.mutateQueue(agent, in: session) { $0.items = [Self.prompt("q1"), Self.prompt("q2")] }
        let home = f.temp.url.path
        let restarted = AgentSupervisor(
            store: f.store, accounts: f.accounts, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": "/usr/bin:/bin", "HOME": home] }, now: { ManagerFixture.now }, paths: f.paths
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
        let directory = f.paths.projectDirectory(session.projectID).appending(path: "queue", directoryHint: .isDirectory)
        try Data().write(to: directory)
        let (_, stream) = try await f.agents.subscribe(agent)
        var events = stream.makeAsyncIterator()
        let result = await f.agents.mutateQueue(agent, in: session) { $0.items.append(Self.prompt("q1")) }
        #expect(result.items.map(\.id) == ["q1"])
        #expect(await f.agents.queue(of: agent, in: session).items.map(\.id) == ["q1"])
        #expect(await Self.nextQueue(&events)?.items.map(\.id) == ["q1"])
    }

    @Test(.timeLimit(.minutes(1)))
    func finishClearRemovesTheFileAndPublishesAnEmptyQueue() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.mutateQueue(agent, in: session) { $0.items.append(Self.prompt("q1")) }
        let url = try file(f, session)
        #expect(FileManager.default.fileExists(atPath: url.path))
        let (_, stream) = try await f.agents.subscribe(agent)
        var events = stream.makeAsyncIterator()
        await f.agents.finishClear(agent, in: session)
        #expect(await Self.nextQueue(&events) == PromptQueue())
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(await f.agents.queue(of: agent, in: session).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func forgetRemovesTheFileAndTheCachedQueue() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        await f.agents.mutateQueue(agent, in: session) { $0.items.append(Self.prompt("q1")) }
        let url = try file(f, session)
        #expect(FileManager.default.fileExists(atPath: url.path))
        let (_, stream) = try await f.agents.subscribe(agent)
        var events = stream.makeAsyncIterator()
        await f.agents.forget([agent])
        #expect(await Self.nextQueue(&events) == PromptQueue())
        #expect(!FileManager.default.fileExists(atPath: url.path))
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
    func droppingAnUncachedQueueStillRemovesItsFile() async throws {
        let f = try await ManagerFixture.make(recordTurns: true)
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try log(f, session).write(PromptQueue(items: [Self.prompt("q1")]), for: agent)
        await f.agents.dropQueue(agent, in: session)
        #expect(try !FileManager.default.fileExists(atPath: file(f, session).path))
    }
}
