import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Project and session Xcode choices through the daemon (#1066, ADR 0031): stored by `project.setXcode`/`session.setXcode`,
/// resolved into `DEVELOPER_DIR` at each agent and terminal launch.
@Suite(.timeLimit(.minutes(1))) struct XcodeChoiceDaemonTests {
    static let inherited = "/Inherited.app/Contents/Developer"
    static let xcode271 = "/Applications/Xcode-27.1.app/Contents/Developer"
    static let xcode272 = "/Applications/Xcode.app/Contents/Developer"

    private static func start(_ setup: AgentDaemon, shell: URL? = nil, listing: FakeXcodeListing) async throws -> Daemon {
        let home = setup.temp.url.path
        let daemon = try await Daemon(
            paths: setup.paths, version: "test",
            environment: { ["PATH": "/usr/bin:/bin", "HOME": home, "DEVELOPER_DIR": Self.inherited] },
            terminalShell: shell, registry: ProcessGroupRegistry(), xcodeListing: listing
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

    /// Runs one turn of `session`'s agent; the events it streamed.
    private static func turn(_ client: DaemonClient, _ session: Session, fake: FakeClaude) async throws -> [AgentEvent] {
        try fake.enqueue(["#await", FakeLine.initialize(), FakeLine.result("ok")])
        let agent = session.agents[0].id
        let (_, stream) = try await client.subscribe(agent: agent)
        var events = stream.makeAsyncIterator()
        #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: agent, text: "hi"))) == .accepted)
        return await events.collect { if case .turnCompleted = $0 { true } else { false } }
    }

    /// `DEVELOPER_DIR` in a new terminal of `session` ("" when unset).
    private static func terminalDeveloperDir(_ client: DaemonClient, _ session: Session) async throws -> String {
        let info = try await client.openTerminal(session: session.id, cols: 200, rows: 24)
        let (_, stream) = try await client.subscribe(terminal: info.id)
        var iterator = stream.makeAsyncIterator()
        var output = ""
        while !output.contains("READY"), case .output(let data)? = await iterator.next() { output += String(decoding: data, as: UTF8.self) }
        try await client.sendInput(Data("echo <<\nenv DEVELOPER_DIR\necho >>\n".utf8), to: info.id)
        output = ""
        while !output.contains(">>"), case .output(let data)? = await iterator.next() { output += String(decoding: data, as: UTF8.self) }
        try await client.closeTerminal(info.id)
        let between = output.components(separatedBy: "<<").last?.components(separatedBy: ">>").first ?? ""
        let lines = between.replacingOccurrences(of: "\r", with: "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return lines.dropFirst().dropLast().joined()
    }

    @Test(.timeLimit(.minutes(1)))
    func agentsAndTerminalsLaunchWithTheSessionsOrElseTheProjectsXcode() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let shellDirectory = setup.temp.url.appending(path: "shell", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shellDirectory, withIntermediateDirectories: true)
        let shell = try FakeShell(directory: shellDirectory)
        let listing = FakeXcodeListing(FakeXcodeListing.installed)
        let daemon = try await Self.start(setup, shell: shell.executable, listing: listing)
        defer { await daemon.stop() }
        let (client, _) = try await DaemonClient.connect(socketPath: setup.paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: setup.folder.path))) else {
            Issue.record("no project")
            return
        }

        // Nothing chosen: the inherited one stays and xcslot isn't asked.
        let plain = try await Self.session(client, project: project.id, name: "plain")
        _ = try await Self.turn(client, plain, fake: setup.fake)
        #expect(setup.fake.launchDeveloperDirs().last == Self.inherited)
        #expect(listing.calls == 0)

        guard case let .project(chosen) = try await client.request(.projectSetXcode(ProjectXcodeParams(projectID: project.id, xcode: "27.1")))
        else {
            Issue.record("no project answer")
            return
        }
        #expect(chosen.xcode == "27.1")
        // The project's choice, for a new session's agent and terminal.
        let byProject = try await Self.session(client, project: project.id, name: "project")
        _ = try await Self.turn(client, byProject, fake: setup.fake)
        #expect(setup.fake.launchDeveloperDirs().last == Self.xcode271)
        #expect(try await Self.terminalDeveloperDir(client, byProject) == Self.xcode271)

        // The session's over the project's.
        let bySession = try await Self.session(client, project: project.id, name: "session")
        guard case let .session(stored) = try await client.request(.sessionSetXcode(SessionXcodeParams(sessionID: bySession.id, xcode: "27C5050")))
        else {
            Issue.record("no session answer")
            return
        }
        #expect(stored.xcode == "27C5050")
        _ = try await Self.turn(client, bySession, fake: setup.fake)
        #expect(setup.fake.launchDeveloperDirs().last == Self.xcode272)
        #expect(try await Self.terminalDeveloperDir(client, bySession) == Self.xcode272)

        // Cleared: the project's again.
        _ = try await client.request(.sessionSetXcode(SessionXcodeParams(sessionID: bySession.id, xcode: nil)))
        #expect(try await Self.terminalDeveloperDir(client, bySession) == Self.xcode271)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingXcodeLaunchesWithTheDefaultAndWarnsTheAgent() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await Self.start(setup, listing: FakeXcodeListing(FakeXcodeListing.installed))
        defer { await daemon.stop() }
        let (client, session) = try await setup.connectWithSession()
        defer { Task { await client.close() } }
        _ = try await client.request(.sessionSetXcode(SessionXcodeParams(sessionID: session.id, xcode: "26.4")))
        let events = try await Self.turn(client, session, fake: setup.fake)
        #expect(setup.fake.launchDeveloperDirs().last == Self.inherited)
        let notices = events.compactMap { if case .notice(let notice) = $0 { notice } else { nil } }
        #expect(notices.map(\.level) == [.warning])
        #expect(notices.first?.text.contains("Xcode 26.4") == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func anExplicitDeveloperDirInConfigWinsOverTheChoice() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        try #"""
        {"claude": {"binaryPath": "\#(setup.fake.executable.path)"},
         "env": {"FAKE_CLAUDE_DIR": "\#(setup.fake.directory.path)", "CLAUDE_CONFIG_DIR": "\#(setup.claudeHome.path)",
                 "DEVELOPER_DIR": "/Config.app/Contents/Developer"},
         "lowSpace": 0}
        """#.write(to: setup.paths.configFile, atomically: true, encoding: .utf8)
        let daemon = try await Self.start(setup, listing: FakeXcodeListing(FakeXcodeListing.installed))
        defer { await daemon.stop() }
        let (client, session) = try await setup.connectWithSession()
        defer { Task { await client.close() } }
        _ = try await client.request(.sessionSetXcode(SessionXcodeParams(sessionID: session.id, xcode: "27.2")))
        _ = try await Self.turn(client, session, fake: setup.fake)
        #expect(setup.fake.launchDeveloperDirs().last == "/Config.app/Contents/Developer")
    }

    @Test(.timeLimit(.minutes(1)))
    func choicesSurviveARestartAndGoWithTheirSessionOrProject() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let listing = FakeXcodeListing(FakeXcodeListing.installed)
        var daemon = try await Self.start(setup, listing: listing)
        var (client, session) = try await setup.connectWithSession()
        _ = try await client.request(.projectSetXcode(ProjectXcodeParams(projectID: session.projectID, xcode: "27")))
        _ = try await client.request(.sessionSetXcode(SessionXcodeParams(sessionID: session.id, xcode: "27C5050")))
        await client.close()
        await daemon.stop()

        daemon = try await Self.start(setup, listing: listing)
        let (reconnected, welcome) = try await DaemonClient.connect(socketPath: setup.paths.socket, clientKind: .test)
        client = reconnected
        #expect(welcome.snapshot.projects.first { $0.id == session.projectID }?.xcode == "27")
        #expect(welcome.snapshot.sessions.first { $0.id == session.id }?.xcode == "27C5050")

        // An archived session's choice can't change; it went with the session.
        _ = try await client.request(.sessionArchive(SessionArchiveParams(sessionID: session.id, removeWorktree: false, force: true)))
        let refused = try await client.request(.sessionSetXcode(SessionXcodeParams(sessionID: session.id, xcode: "27.1")))
        #expect(refused.failureCode == .invalidRequest)
        #expect(try await client.request(.sessionSetXcode(SessionXcodeParams(sessionID: SessionID(host: session.id.host), xcode: nil)))
            .failureCode == .notFound)

        // A removed project's choice isn't remembered: added again, it has none.
        _ = try await client.request(.projectRemove(ProjectRemoveParams(projectID: session.projectID, removeWorktrees: false, force: true)))
        guard case let .project(again) = try await client.request(.projectAdd(ProjectAddParams(path: setup.folder.path))) else {
            Issue.record("no project")
            return
        }
        #expect(again.xcode == nil)
        #expect(try await client.request(.projectSetXcode(ProjectXcodeParams(projectID: session.projectID, xcode: "27")))
            .failureCode == .notFound)
        #expect(try await client.request(.projectSetXcode(ProjectXcodeParams(projectID: again.id, xcode: "/Applications/Xcode.app")))
            .failureCode == .invalidRequest)
        await client.close()
        await daemon.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theListIsTheHostsXcodes() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await Self.start(setup, listing: FakeXcodeListing(FakeXcodeListing.installed))
        defer { await daemon.stop() }
        let (client, _) = try await DaemonClient.connect(socketPath: setup.paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        guard case let .xcodes(list) = try await client.request(.xcodeList) else {
            Issue.record("no list")
            return
        }
        #expect(list.xcodes.map(\.build) == ["27D5001a", "27C5050", "27B52"])
    }
}

extension Response {
    /// The error code of a `.failure`, else nil.
    fileprivate var failureCode: ProtocolError.Code? {
        if case .failure(let error) = self { error.code } else { nil }
    }
}
