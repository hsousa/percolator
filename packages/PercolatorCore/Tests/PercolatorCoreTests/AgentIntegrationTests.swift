import Foundation
import Synchronization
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
              case let .sessionCreated(sessionCreated) = try await client.request(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))), case let session = sessionCreated.session else {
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

@Suite(.timeLimit(.minutes(1))) struct AgentIntegrationTests {
    @Test(.timeLimit(.minutes(1)))
    func aTurnWithAnApprovalStreamsToSubscribers() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await setup.start()
        defer { await daemon.stop() }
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
        defer { await daemon.stop() }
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
        defer { await daemon.stop() }
        let (client, session) = try await setup.connectWithSession()
        let agent = session.agents[0].id

        _ = try await client.subscribe(agent: agent)
        #expect(daemon.conversationSubscriberCount(agent) == 1)
        await client.close()
        #expect(await TerminalProbe.eventually { daemon.conversationSubscriberCount(agent) == 0 })
    }

    @Test(.timeLimit(.minutes(1)))
    func resubscribingReplacesTheStreamWithoutGapsOrDuplicates() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await setup.start()
        defer { await daemon.stop() }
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
        defer { await daemon.stop() }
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

    @Test(.timeLimit(.minutes(1)))
    func aTurnCutOffByARestartIsMarkedAndTheNextPromptResumes() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let first = try await setup.start()
        let (client, session) = try await setup.connectWithSession()
        let agent = session.agents[0].id
        try setup.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("Working on it"), "#hang"])
        var events = client.events.makeAsyncIterator()
        #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: agent, text: "long task"))) == .accepted)
        _ = await events.statuses(of: session.id, from: .idle, until: .running)
        // `running` is published before the process spawns; wait until the fake has read the prompt so the turn is truly in flight.
        // initialize, get_settings, then the prompt.
        #expect(try await setup.fake.waitForStdin(count: 3).count == 3)
        await client.close()
        await first.stop()

        let second = try await setup.start()
        defer { await second.stop() }
        let (again, welcome) = try await DaemonClient.connect(socketPath: setup.paths.socket, clientKind: .test)
        defer { Task { await again.close() } }
        let restored = try #require(welcome.snapshot.sessions.first { $0.id == session.id })
        #expect(restored.status == .stopped)
        #expect(restored.agents[0].lastExit?.reason == .daemonRestart)
        let claudeID = try #require(restored.agents[0].conversationID)

        // What Claude wrote before it was stopped.
        let transcript = setup.claudeHome.appending(path: "projects", directoryHint: .isDirectory)
            .appending(path: ClaudeTranscripts.folderName(forWorkspace: setup.folder), directoryHint: .isDirectory)
            .appending(path: "\(claudeID).jsonl")
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: ClaudeFixtures.url("transcript-interrupt-then-deny"), to: transcript)

        let (snapshot, stream) = try await again.subscribe(agent: agent)
        #expect(snapshot.conversation.pendingRequests.isEmpty)
        #expect(snapshot.conversation.items.contains { if case let .user(message) = $0 { message.text == "Write a 400-word story about a lighthouse." } else { false } })

        try setup.fake.enqueue(FakeLine.textTurn(reply: "Resumed"))
        var streamed = stream.makeAsyncIterator()
        #expect(try await again.request(.agentPrompt(AgentPromptParams(agentID: agent, text: "continue"))) == .accepted)
        _ = await streamed.collect { if case .turnCompleted = $0 { true } else { false } }
        #expect(setup.fake.launches().count == 2)
        // The resume pair, wherever it sits (a daemon that finds percolator-mcp adds its flags after it).
        let last = try #require(setup.fake.launches().last)
        #expect(last.firstIndex(of: "--resume").map { last[$0 + 1] } == claudeID)
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownStopsAgentsWhileASlowRequestIsStillDraining() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let home = setup.temp.url.path
        let armed = Mutex(false)
        let gate = Mutex<CheckedContinuation<Void, Never>?>(nil)
        let daemon = try await Daemon(paths: setup.paths, version: "test", environment: {
            // Startup, the creates and the first prompt are fast; once armed (the second prompt), it hangs inside its
            // launch preparation until released.
            if armed.withLock({ $0 }) {
                await withCheckedContinuation { continuation in gate.withLock { $0 = continuation } }
            }
            return ["PATH": "/usr/bin:/bin", "HOME": home]
        })
        try await daemon.start()
        let (client, first) = try await setup.connectWithSession()
        defer { Task { await client.close() } }
        guard case let .sessionCreated(secondCreated) = try await client.request(.sessionCreate(SessionCreateParams(projectID: first.projectID, name: "other", workspace: .root))), case let second = secondCreated.session else {
            Issue.record("expected a session"); return
        }
        try setup.fake.enqueue(["#await", FakeLine.initialize(), "#hang"])
        #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: first.agents[0].id, text: "one"))) == .accepted)
        #expect(await daemon.isAgentProcessRunning(first.agents[0].id))

        armed.withLock { $0 = true }
        let slow = Task { try? await client.request(.agentPrompt(AgentPromptParams(agentID: second.agents[0].id, text: "two"))) }
        for _ in 0 ..< 250 where gate.withLock({ $0 }) == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(gate.withLock { $0 } != nil, "the second request must be in flight")

        let stopping = Task { await daemon.stop() }
        var stopped = false
        for _ in 0 ..< 250 {
            if await !daemon.isAgentProcessRunning(first.agents[0].id) { stopped = true; break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(stopped, "agents must stop even though the drain is still waiting on the slow request")

        gate.withLock { $0 }?.resume()
        await stopping.value
        _ = await slow.value
    }

    @Test(.timeLimit(.minutes(1)))
    func historyPagesThroughTheDaemon() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await setup.start()
        defer { await daemon.stop() }
        let (client, session) = try await setup.connectWithSession()
        defer { Task { await client.close() } }
        let agent = session.agents[0].id
        try setup.fake.enqueue(FakeLine.textTurn(reply: "Hi"))

        let (_, stream) = try await client.subscribe(agent: agent)
        var events = stream.makeAsyncIterator()
        #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: agent, text: "hello"))) == .accepted)
        _ = await events.collect { if case .turnCompleted = $0 { true } else { false } }

        let (snapshot, _) = try await client.subscribe(agent: agent)
        #expect(snapshot.firstIndex == 0)
        #expect(!snapshot.hasMore)
        let end = snapshot.conversation.items.count
        let page = try await client.history(agent: agent, before: end, limit: 1)
        #expect(page.firstIndex == end - 1)
        #expect(page.items == [snapshot.conversation.items[end - 1]])
        #expect(page.hasMore == (end > 1))
    }
}
