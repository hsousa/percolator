import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `XCSLOT_CHECKOUT`/`_LABEL`/`XCSLOT_SIM_ISOLATION` (#1016): set on a session's agent and terminal launches only.
@Suite(.timeLimit(.minutes(1))) struct CheckoutEnvironmentTests {
    private static func config(isolation: Bool) -> ResolvedConfig {
        var config = ResolvedConfig(PercolatorConfig())
        config.xcslot.simIsolation = isolation
        return config
    }

    private static func session(_ workspace: Workspace, project: Project) -> Session {
        Session(id: SessionID(host: HostID(rawValue: "local")), projectID: project.id, name: "s", workspace: workspace, status: .idle, agents: [], createdAt: Date(),
                lastActivityAt: Date())
    }

    @Test func aRootSessionIsLabelledByItsProjectAndSymlinksAreResolved() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let real = temp.url.appending(path: "app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = temp.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let project = Project(id: ProjectID(host: HostID(rawValue: "local")), name: "Display Name", path: link.path, isGitRepository: false)
        let environment = CheckoutEnvironment.adding(
            to: ["PATH": "/bin"], session: Self.session(.root, project: project), project: project, config: Self.config(isolation: true))
        #expect(environment == ["PATH": "/bin", "XCSLOT_CHECKOUT": real.canonicalized.path, "XCSLOT_CHECKOUT_LABEL": "link"])
    }

    @Test func aWorktreeSessionIsLabelledByProjectAndWorktreeFolders() {
        let project = Project(id: ProjectID(host: HostID(rawValue: "local")), name: "p", path: "/nowhere/app", isGitRepository: false)
        let workspace = Workspace.worktree(path: "/nowhere/trees/wt-12", branch: "b", baseRef: nil, owned: true)
        let environment = CheckoutEnvironment.adding(
            to: ["XCSLOT_CHECKOUT": "/stale", "XCSLOT_CHECKOUT_LABEL": "stale"], session: Self.session(workspace, project: project),
            project: project, config: Self.config(isolation: false))
        #expect(environment == [
            "XCSLOT_CHECKOUT": "/nowhere/trees/wt-12", "XCSLOT_CHECKOUT_LABEL": "app-wt-12", "XCSLOT_SIM_ISOLATION": "0",
        ])
    }

    @Test func anOptOutAlreadyInTheEnvironmentStaysWhileTheSettingIsOn() {
        let project = Project(id: ProjectID(host: HostID(rawValue: "local")), name: "p", path: "/nowhere/app", isGitRepository: false)
        let environment = CheckoutEnvironment.adding(
            to: ["XCSLOT_SIM_ISOLATION": "0"], session: Self.session(.root, project: project), project: project,
            config: Self.config(isolation: true))
        #expect(environment["XCSLOT_SIM_ISOLATION"] == "0")
    }

    @Test func clearingDropsOnlyAnInheritedCheckoutAndScreenChoice() {
        let base = ["XCSLOT_CHECKOUT": "/stale", "XCSLOT_CHECKOUT_LABEL": "stale", "XCSLOT_SIM_ISOLATION": "0", "XCSLOT_UI_SCREEN": "1", "PATH": "/bin"]
        #expect(CheckoutEnvironment.clearing(base) == ["XCSLOT_SIM_ISOLATION": "0", "PATH": "/bin"])
    }

    private static func project(uiTestsScreen: Bool?) -> Project {
        Project(id: ProjectID(host: HostID(rawValue: "local")), name: "p", path: "/nowhere/app", isGitRepository: false, uiTestsScreen: uiTestsScreen)
    }

    /// Agents never take the screen unless the project says so (#1011): unset is `0`.
    @Test(arguments: [(true as Bool?, "1"), (false, "0"), (nil, "0")] as [(Bool?, String)])
    func anAgentLaunchGetsTheProjectsScreenChoiceOrZero(choice: Bool?, expected: String) {
        let environment = CheckoutEnvironment.addingUIScreen(
            to: ["XCSLOT_UI_SCREEN": "stale", "PATH": "/bin"], project: Self.project(uiTestsScreen: choice), launch: .agent)
        #expect(environment == ["XCSLOT_UI_SCREEN": expected, "PATH": "/bin"])
    }

    /// A terminal is the person's: unset leaves the checkout's `.percolator.json` to decide (no variable).
    @Test(arguments: [(true as Bool?, "1" as String?), (false, "0"), (nil, nil)] as [(Bool?, String?)])
    func aTerminalLaunchGetsTheChoiceOnlyWhenSet(choice: Bool?, expected: String?) {
        let environment = CheckoutEnvironment.addingUIScreen(
            to: ["PATH": "/bin"], project: Self.project(uiTestsScreen: choice), launch: .terminal)
        #expect(environment["XCSLOT_UI_SCREEN"] == expected)
        #expect(environment["PATH"] == "/bin")
    }
}

/// The same through the daemon: agent and terminal launches of a root and a worktree session; probes get none.
@Suite(.timeLimit(.minutes(1))) struct CheckoutEnvironmentDaemonTests {
    private static func environment(_ home: String) -> @Sendable () async -> [String: String] {
        // As from a daemon started in another session's terminal.
        { ["PATH": "/usr/bin:/bin", "HOME": home, "XCSLOT_CHECKOUT": "/stale", "XCSLOT_CHECKOUT_LABEL": "stale"] }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func agentsAndTerminalsCarryTheirSessionsCheckout(isolation: Bool) async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        if !isolation {
            try #"""
            {"claude": {"binaryPath": "\#(setup.fake.executable.path)"},
             "env": {"FAKE_CLAUDE_DIR": "\#(setup.fake.directory.path)", "CLAUDE_CONFIG_DIR": "\#(setup.claudeHome.path)"},
             "xcslot": {"simIsolation": false}}
            """#.write(to: setup.paths.configFile, atomically: true, encoding: .utf8)
        }
        let shellDirectory = setup.temp.url.appending(path: "shell", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shellDirectory, withIntermediateDirectories: true)
        let shell = try FakeShell(directory: shellDirectory)
        let repo = try await GitFixture.makeRepository(in: setup.temp.url)
        let daemon = try await Daemon(
            paths: setup.paths, version: "test", environment: Self.environment(setup.temp.url.path),
            terminalShell: shell.executable, registry: ProcessGroupRegistry()
        )
        try await daemon.start()
        defer { await daemon.stop() }
        let (client, _) = try await DaemonClient.connect(socketPath: setup.paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: repo.path))) else {
            Issue.record("no project")
            return
        }
        let optOut = isolation ? "unset" : "0"

        for (index, workspace) in [WorkspaceRequest.root, .newWorktree(branch: nil, baseRef: nil)].enumerated() {
            let params = SessionCreateParams(projectID: project.id, name: "s\(index)", workspace: workspace)
            guard case let .sessionCreated(created) = try await client.request(.sessionCreate(params)) else {
                Issue.record("no session")
                return
            }
            let folder: URL
            let label: String
            if case let .worktree(path, _, _, _) = created.session.workspace {
                folder = URL(fileURLWithPath: path)
                label = "\(repo.lastPathComponent)-\(folder.lastPathComponent)"
            } else {
                folder = repo
                label = repo.lastPathComponent
            }
            let expected = "\(folder.canonicalized.path)|\(label)|\(optOut)"

            try setup.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.result("ok")])
            let agent = created.session.agents[0].id
            let (_, stream) = try await client.subscribe(agent: agent)
            var events = stream.makeAsyncIterator()
            #expect(try await client.request(.agentPrompt(AgentPromptParams(agentID: agent, text: "hi"))) == .accepted)
            _ = await events.collect { if case .turnCompleted = $0 { true } else { false } }
            #expect(setup.fake.launchCheckouts().last == expected)

            let info = try await client.openTerminal(session: created.session.id, cols: 200, rows: 24)
            let (_, terminalEvents) = try await client.subscribe(terminal: info.id)
            var iterator = terminalEvents.makeAsyncIterator()
            var output = ""
            // Input sent before the shell's `stty -echo` would come back as typed.
            while !output.contains("READY"), case .output(let data)? = await iterator.next() {
                output += String(decoding: data, as: UTF8.self)
            }
            try await client.sendInput(Data("echo <<\nenv XCSLOT_CHECKOUT\nenv XCSLOT_CHECKOUT_LABEL\nenv XCSLOT_SIM_ISOLATION\necho >>\n".utf8), to: info.id)
            output = ""
            while !output.contains(">>"), case .output(let data)? = await iterator.next() {
                output += String(decoding: data, as: UTF8.self)
            }
            let between = output.components(separatedBy: "<<").last?.components(separatedBy: ">>").first ?? ""
            let values = between.replacingOccurrences(of: "\r", with: "").split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init).dropFirst().dropLast()
            #expect(Array(values) == [folder.canonicalized.path, label, isolation ? "" : "0"])
            try await client.closeTerminal(info.id)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aProbeLaunchCarriesNoCheckout() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await Daemon(
            paths: setup.paths, version: "test", environment: Self.environment(setup.temp.url.path),
            terminalShell: nil, registry: ProcessGroupRegistry(), catalogProbe: true
        )
        try await daemon.start()
        defer { await daemon.stop() }
        #expect(await waitFor { !setup.fake.launchCheckouts().isEmpty })
        #expect(Set(setup.fake.launchCheckouts()) == ["unset|unset|unset"])
    }
}
