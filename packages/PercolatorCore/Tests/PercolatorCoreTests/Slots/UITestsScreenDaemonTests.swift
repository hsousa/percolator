import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The project's "UI tests on this Mac's screen" choice through the daemon (#1011): stored by `project.setUITestsScreen`,
/// put into each agent (`1`/`0`, unset = `0`) and terminal (`1`/`0`, unset = nothing) launch as `XCSLOT_UI_SCREEN`.
@Suite(.timeLimit(.minutes(1))) struct UITestsScreenDaemonTests {
    private static func start(_ setup: AgentDaemon, shell: URL? = nil) async throws -> Daemon {
        let home = setup.temp.url.path
        let daemon = try await Daemon(
            paths: setup.paths, version: "test",
            // As from a daemon started in a terminal that allowed the screen.
            environment: { ["PATH": "/usr/bin:/bin", "HOME": home, "XCSLOT_UI_SCREEN": "1"] },
            terminalShell: shell, registry: ProcessGroupRegistry()
        )
        try await daemon.start()
        return daemon
    }

    private static func session(_ client: DaemonClient, project: ProjectID, name: String) async throws -> Session {
        guard case let .sessionCreated(created) = try await client.request(
            .sessionCreate(SessionCreateParams(projectID: project, name: name, workspace: .root)))
        else { throw ClientError.unexpectedResponse }
        return created.session
    }

    private static func turn(_ client: DaemonClient, _ session: Session, fake: FakeClaude) async throws {
        try fake.enqueue(["#await", FakeLine.initialize(), FakeLine.result("ok")])
        let agent = session.agents[0].id
        let (_, stream) = try await client.subscribe(agent: agent)
        var events = stream.makeAsyncIterator()
        #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: agent, text: "hi"))) == .accepted)
        _ = await events.collect { if case .turnCompleted = $0 { true } else { false } }
    }

    /// `XCSLOT_UI_SCREEN` in a new terminal of `session` ("" when unset).
    private static func terminalUIScreen(_ client: DaemonClient, _ session: Session) async throws -> String {
        let info = try await client.openTerminal(session: session.id, cols: 200, rows: 24)
        let (_, stream) = try await client.subscribe(terminal: info.id)
        var iterator = stream.makeAsyncIterator()
        var output = ""
        while !output.contains("READY"), case .output(let data)? = await iterator.next() { output += String(decoding: data, as: UTF8.self) }
        try await client.sendInput(Data("echo <<\nenv XCSLOT_UI_SCREEN\necho >>\n".utf8), to: info.id)
        output = ""
        while !output.contains(">>"), case .output(let data)? = await iterator.next() { output += String(decoding: data, as: UTF8.self) }
        try await client.closeTerminal(info.id)
        let between = output.components(separatedBy: "<<").last?.components(separatedBy: ">>").first ?? ""
        let lines = between.replacingOccurrences(of: "\r", with: "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return lines.dropFirst().dropLast().joined()
    }

    private static func set(_ client: DaemonClient, _ project: ProjectID, _ allowed: Bool?) async throws -> Response {
        try await client.request(.projectSetUITestsScreen(ProjectUITestsScreenParams(projectID: project, allowed: allowed)))
    }

    @Test(.timeLimit(.minutes(1)))
    func agentsAndTerminalsGetTheProjectsChoiceAndNeverAnInheritedOne() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let shellDirectory = setup.temp.url.appending(path: "shell", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shellDirectory, withIntermediateDirectories: true)
        let shell = try FakeShell(directory: shellDirectory)
        let daemon = try await Self.start(setup, shell: shell.executable)
        defer { await daemon.stop() }
        let (client, session) = try await setup.connectWithSession()
        defer { Task { await client.close() } }

        // Nothing chosen: agents never take the screen, a terminal gets nothing (the inherited `1` is not passed on).
        try await Self.turn(client, session, fake: setup.fake)
        #expect(setup.fake.launchUIScreens().last == "0")
        #expect(try await Self.terminalUIScreen(client, session) == "")

        // A running agent keeps its launch: each choice is read by a new session's agent.
        _ = try await Self.set(client, session.projectID, true)
        let allowed = try await Self.session(client, project: session.projectID, name: "allowed")
        try await Self.turn(client, allowed, fake: setup.fake)
        #expect(setup.fake.launchUIScreens().last == "1")
        #expect(try await Self.terminalUIScreen(client, session) == "1")

        _ = try await Self.set(client, session.projectID, false)
        let refused = try await Self.session(client, project: session.projectID, name: "refused")
        try await Self.turn(client, refused, fake: setup.fake)
        #expect(setup.fake.launchUIScreens().last == "0")
        #expect(try await Self.terminalUIScreen(client, session) == "0")

        _ = try await Self.set(client, session.projectID, nil)
        #expect(try await Self.terminalUIScreen(client, session) == "")
    }

    @Test(.timeLimit(.minutes(1)))
    func anExplicitValueInConfigWinsOverTheChoice() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        try #"""
        {"claude": {"binaryPath": "\#(setup.fake.executable.path)"},
         "env": {"FAKE_CLAUDE_DIR": "\#(setup.fake.directory.path)", "CLAUDE_CONFIG_DIR": "\#(setup.claudeHome.path)",
                 "XCSLOT_UI_SCREEN": "1"},
         "lowSpace": 0}
        """#.write(to: setup.paths.configFile, atomically: true, encoding: .utf8)
        let daemon = try await Self.start(setup)
        defer { await daemon.stop() }
        let (client, session) = try await setup.connectWithSession()
        defer { Task { await client.close() } }
        _ = try await Self.set(client, session.projectID, false)
        try await Self.turn(client, session, fake: setup.fake)
        #expect(setup.fake.launchUIScreens().last == "1")
    }

    @Test(.timeLimit(.minutes(1)))
    func theChoiceIsStoredClearedKeptAcrossARestartAndRefusedForAMissingProject() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        var daemon = try await Self.start(setup)
        var (client, session) = try await setup.connectWithSession()
        guard case let .project(chosen) = try await Self.set(client, session.projectID, true) else {
            Issue.record("no project answer")
            return
        }
        #expect(chosen.uiTestsScreen == true)
        // The same value answers the stored project.
        guard case let .project(same) = try await Self.set(client, session.projectID, true) else {
            Issue.record("no project answer")
            return
        }
        #expect(same == chosen)
        await client.close()
        await daemon.stop()

        daemon = try await Self.start(setup)
        let (reconnected, welcome) = try await DaemonClient.connect(socketPath: setup.paths.socket, clientKind: .test)
        client = reconnected
        #expect(welcome.snapshot.projects.first { $0.id == session.projectID }?.uiTestsScreen == true)
        guard case let .project(cleared) = try await Self.set(client, session.projectID, nil) else {
            Issue.record("no project answer")
            return
        }
        #expect(cleared.uiTestsScreen == nil)

        // A removed project's choice isn't remembered: added again, it has none.
        _ = try await Self.set(client, session.projectID, false)
        _ = try await client.request(.projectRemove(ProjectRemoveParams(projectID: session.projectID, removeWorktrees: false, force: true)))
        guard case let .project(again) = try await client.request(.projectAdd(ProjectAddParams(path: setup.folder.path))) else {
            Issue.record("no project")
            return
        }
        #expect(again.uiTestsScreen == nil)
        #expect(try await Self.set(client, session.projectID, true).failureCode == .notFound)
        await client.close()
        await daemon.stop()
    }
}
