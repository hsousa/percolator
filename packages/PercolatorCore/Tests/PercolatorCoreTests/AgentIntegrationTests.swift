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
    func unsubscribingEndsTheStreamAndUnknownAgentsFail() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await setup.start()
        defer { daemon.stop() }
        let (client, session) = try await setup.connectWithSession()
        defer { Task { await client.close() } }

        let (_, stream) = try await client.subscribe(agent: session.agents[0].id)
        try await client.unsubscribe(agent: session.agents[0].id)
        var events = stream.makeAsyncIterator()
        #expect(await events.next() == nil)

        await #expect(throws: ProtocolError.self) {
            _ = try await client.subscribe(agent: AgentID(host: daemon.hostID, local: "nope"))
        }
    }
}
