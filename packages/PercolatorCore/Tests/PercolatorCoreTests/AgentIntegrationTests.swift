import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// A daemon whose agents run the fake `claude`.
struct AgentDaemon {
    let temp: TempDir
    let paths: PercolatorPaths
    let fake: FakeClaude
    let claudeHome: URL
    let folder: URL

    init() throws {
        temp = try TempDir()
        paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        fake = try FakeClaude.make(in: temp.url)
        claudeHome = temp.url.appending(path: "claude-home", directoryHint: .isDirectory)
        try ManagerFixture.writeConfig(paths: paths, fake: fake, claudeHome: claudeHome)
        folder = temp.url.appending(path: "notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func start() async throws -> Daemon {
        let home = temp.url.path
        let daemon = try await Daemon(paths: paths, version: "test", environment: { ["PATH": "/usr/bin:/bin", "HOME": home] })
        try await daemon.start()
        return daemon
    }

    /// Connects, adds `folder` and creates a root session in it.
    func connectWithSession() async throws -> (client: DaemonClient, session: Session) {
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: folder.path))),
              case let .session(session) = try await client.request(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))) else {
            throw ClientError.unexpectedResponse
        }
        return (client, session)
    }
}

extension AsyncStream<AgentStreamEvent>.Iterator {
    /// Events up to and including the first one matching `stop`.
    mutating func collect(until stop: (AgentEvent) -> Bool) async -> [AgentEvent] {
        var seen: [AgentEvent] = []
        while let streamed = await next() {
            seen.append(streamed.event)
            if stop(streamed.event) { break }
        }
        return seen
    }
}

@Suite struct AgentIntegrationTests {
    @Test(.timeLimit(.minutes(1)))
    func aTurnWithAnApprovalStreamsToSubscribers() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await setup.start()
        defer { daemon.stop() }
        let (client, session) = try await setup.connectWithSession()
        defer { Task { await client.close() } }
        let agent = session.agents[0].id
        try setup.fake.enqueue([
            "#await",
            FakeLine.initialize(),
            FakeLine.toolUse(id: "t1", command: "ls"),
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls"),
            "#await",
            FakeLine.toolResult(toolUseID: "t1", content: "a.txt"),
            FakeLine.text("Listed", messageID: "msg_2"),
            FakeLine.result("Listed"),
        ])

        let (snapshot, stream) = try await client.subscribe(agent: agent)
        #expect(snapshot.conversation.items.isEmpty)
        var events = stream.makeAsyncIterator()
        #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: agent, text: "list"))) == .accepted)

        var received = await events.collect { if case .permissionRequested = $0 { true } else { false } }
        #expect(try await client.request(.agentRespond(AgentRespondParams(agentID: agent, requestID: "r1", decision: .allow))) == .accepted)
        received += await events.collect { if case .turnCompleted = $0 { true } else { false } }

        var conversation = snapshot.conversation
        for event in received { conversation.apply(event) }
        guard case let .user(prompt) = conversation.items.first else { Issue.record("expected the prompt first"); return }
        #expect(prompt.text == "list")
        #expect(conversation.toolResults["t1"]?.content == "a.txt")
        #expect(conversation.pendingRequests.isEmpty)
        #expect(received.contains(.permissionResolved(PermissionResolution(requestID: "r1", outcome: .allowed))))
    }

    @Test(.timeLimit(.minutes(1)))
    func unsubscribingCancelsTheServerStreamAndUnknownAgentsFail() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await setup.start()
        defer { daemon.stop() }
        let (client, session) = try await setup.connectWithSession()
        defer { Task { await client.close() } }
        let agent = session.agents[0].id

        let (_, stream) = try await client.subscribe(agent: agent)
        #expect(daemon.conversationSubscriberCount(agent) == 1)
        try await client.unsubscribe(agent: agent)
        // The server has stopped forwarding by the time it answers.
        #expect(daemon.conversationSubscriberCount(agent) == 0)
        var events = stream.makeAsyncIterator()
        #expect(await events.next() == nil)

        let error = await #expect(throws: ProtocolError.self) {
            _ = try await client.subscribe(agent: AgentID(host: daemon.hostID, local: "nope"))
        }
        #expect(error?.code == .notFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func aDroppedConnectionReleasesItsServerSubscriptions() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await setup.start()
        defer { daemon.stop() }
        let (client, session) = try await setup.connectWithSession()
        let agent = session.agents[0].id

        _ = try await client.subscribe(agent: agent)
        #expect(daemon.conversationSubscriberCount(agent) == 1)
        await client.close()
        while daemon.conversationSubscriberCount(agent) != 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func resubscribingReplacesTheStreamWithoutGapsOrDuplicates() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await setup.start()
        defer { daemon.stop() }
        let (client, session) = try await setup.connectWithSession()
        defer { Task { await client.close() } }
        let agent = session.agents[0].id
        try setup.fake.enqueue([
            "#await",
            FakeLine.initialize(),
            FakeLine.toolUse(id: "t1", command: "ls"),
            FakeLine.permission(requestID: "r1", toolUseID: "t1", command: "ls"),
            "#await",
            FakeLine.toolResult(toolUseID: "t1", content: "a.txt"),
            FakeLine.text("Listed", messageID: "msg_2"),
            FakeLine.result("Listed"),
        ])

        let (_, first) = try await client.subscribe(agent: agent)
        var firstEvents = first.makeAsyncIterator()
        #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: agent, text: "list"))) == .accepted)
        _ = await firstEvents.collect { if case .permissionRequested = $0 { true } else { false } }

        let (snapshot, second) = try await client.subscribe(agent: agent)
        #expect(!snapshot.conversation.items.isEmpty)
        #expect(snapshot.conversation.pendingRequests.count == 1)
        #expect(await firstEvents.next() == nil)

        #expect(try await client.request(.agentRespond(AgentRespondParams(agentID: agent, requestID: "r1", decision: .allow))) == .accepted)
        var conversation = snapshot.conversation
        var seqs: [UInt64] = []
        var events = second.makeAsyncIterator()
        while let streamed = await events.next() {
            seqs.append(streamed.seq)
            conversation.apply(streamed.event)
            if case .turnCompleted = streamed.event { break }
        }
        #expect(seqs.first == snapshot.seq + 1)
        #expect(seqs == Array(seqs.first!...seqs.last!))

        let (fresh, _) = try await client.subscribe(agent: agent)
        #expect(fresh.conversation == conversation)
        #expect(fresh.seq == seqs.last)
    }

    @Test(.timeLimit(.minutes(1)))
    func subscribingBeforeHelloIsRejected() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await setup.start()
        defer { daemon.stop() }
        let raw = try await FramedConnection.connect(unixPath: setup.paths.socket.path)
        defer { raw.cancel() }
        var responses = raw.frames.makeAsyncIterator()

        let agent = AgentID(host: daemon.hostID, local: "any")
        try await raw.send(Envelope.request(id: 1, .agentSubscribe(AgentTarget(agentID: agent))).frame())
        guard case let .response(id, .failure(error)) = try Envelope(frame: try #require(await responses.next())) else {
            Issue.record("expected failure"); return
        }
        #expect(id == 1)
        #expect(error.code == .invalidRequest)
        #expect(error.message == "hello required")
    }
}
