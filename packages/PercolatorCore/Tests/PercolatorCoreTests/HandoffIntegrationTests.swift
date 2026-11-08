import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

@Suite(.serialized, .timeLimit(.minutes(2))) struct HandoffIntegrationTests {
    @Test(.timeLimit(.minutes(2)))
    func aHandoffSurvivesACleanDaemonRestartAndTheTuiComesBack() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        let fake = try FakeClaude.make(in: temp.url)
        let claudeHome = temp.url.appending(path: "claude-home", directoryHint: .isDirectory)
        try ManagerFixture.writeConfig(paths: paths, fake: fake, claudeHome: claudeHome)
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let shellDirectory = temp.url.appending(path: "shell", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shellDirectory, withIntermediateDirectories: true)
        let shell = try FakeShell(directory: shellDirectory)
        let registry = ProcessGroupRegistry()
        let home = temp.url.path
        func daemon() async throws -> Daemon {
            let daemon = try await Daemon(
                paths: paths, version: "test", environment: { ["PATH": "/usr/bin:/bin", "HOME": home] },
                terminalShell: shell.executable, registry: registry
            )
            try await daemon.start()
            return daemon
        }

        let first = try await daemon()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: repo.path))),
              case let .sessionCreated(sessionCreated) = try await client.request(.sessionCreate(SessionCreateParams(projectID: project.id, name: "main", workspace: .root))), case let session = sessionCreated.session else {
            Issue.record("setup failed"); return
        }
        let agent = session.agents[0].id
        try fake.enqueue(FakeLine.textTurn(reply: "Hi"))
        let (_, events) = try await client.subscribe(agent: agent)
        try await client.prompt("hello", to: agent)
        for await streamed in events { if case .turnCompleted = streamed.event { break } }
        let (peek, afterTurn) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        await peek.close()
        let claudeID = try #require(afterTurn.snapshot.sessions.first { $0.id == session.id }?.agents.first?.conversationID)
        let transcript = claudeHome.appending(path: "projects/\(ClaudeTranscripts.folderName(forWorkspace: repo))/\(claudeID).jsonl")
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: transcript)

        let info = try await client.openInTerminal(agent: agent, interrupt: false, cols: 80, rows: 24)
        #expect(info.agentID == agent)
        await client.close()
        await first.stop() // a clean stop leaves the terminal `running` on disk

        let second = try await daemon()
        defer { Task { await second.stop() } }
        let (again, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await again.close() } }
        let restored = try #require(welcome.snapshot.sessions.first { $0.id == session.id })
        #expect(restored.agents[0].mode == .terminal)
        let terminal = try #require(restored.terminals.first)
        #expect(terminal.agentID == agent && terminal.state == .running && terminal.restoredAt != nil)

        // The TUI is back: it ran again, after the restore marker (the first run's output may
        // not have reached the scrollback before the stop).
        let (_, output) = try await again.subscribe(terminal: terminal.id)
        var seen = ""
        func ranAgain() -> Bool { seen.components(separatedBy: "terminal restored]").last?.contains("TUI:--resume") == true && seen.contains("terminal restored]") }
        for await event in output {
            if case .output(let data) = event { seen += String(decoding: data, as: UTF8.self) }
            if ranAgain() { break }
        }
        #expect(ranAgain())

        // Returning works after the restart.
        let returned = try await again.returnToRendered(agent: agent)
        #expect(returned.agents[0].mode == .rendered)
        #expect(returned.terminals.isEmpty)
    }
}
