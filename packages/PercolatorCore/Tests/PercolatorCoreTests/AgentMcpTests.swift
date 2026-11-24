import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// The percolator MCP server given to agent launches (#258): one token per launch, revoked when the launch ends, the
/// session is archived or the daemon stops; and an agent's `browser_open` reaching its session end to end.
@Suite(.timeLimit(.minutes(1))) struct AgentMcpTests {
    struct Rig {
        let f: ManagerFixture
        let tokens: ToolTokenRegistry
        let server: DaemonServer
        let session: Session
        var agent: AgentID { session.agents[0].id }

        func teardown() async {
            await f.agents.shutdown()
            await server.stop()
            await f.terminals.shutdown()
            f.temp.remove()
        }
    }

    /// A manager whose agents get the MCP server (`command`), served on the fixture's socket.
    static func rig(command: URL?, providers: AgentProviders) async throws -> Rig {
        let tokens = ToolTokenRegistry()
        let f = try await ManagerFixture.make(providers: providers, mcp: (tokens, command))
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let server = DaemonServer(socketPath: f.socket, handler: handler, hub: f.hub, terminals: f.terminals, gate: .test, toolTokens: tokens)
        try await server.start()
        let session = try await f.rootSession()
        return Rig(f: f, tokens: tokens, server: server, session: session)
    }

    /// Runs `body` on a fresh rig and tears it down afterwards (awaited, also when `body` throws).
    static func withRig(
        command: URL? = URL(fileURLWithPath: "/usr/bin/true"), providers: AgentProviders = .default, _ body: (Rig) async throws -> Void
    ) async throws {
        let rig = try await rig(command: command, providers: providers)
        do {
            try await body(rig)
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    /// The `--mcp-config` path of each launch that had one.
    static func configFiles(_ fake: FakeClaude) -> [String] {
        fake.launches().compactMap { arguments in
            arguments.firstIndex(of: "--mcp-config").map { arguments[$0 + 1] }
        }
    }

    static func server(_ config: JSONValue) -> JSONValue? { config["mcpServers"]?["percolator"] }
    static func token(_ config: JSONValue) -> String? { server(config)?["env"]?[McpServerLaunch.tokenVariable]?.stringValue }

    @Test func theVariablesAreTheOnesTheKitReads() {
        #expect(McpServerLaunch.socketVariable == MCPLaunch.socketVariable)
        #expect(McpServerLaunch.tokenVariable == MCPLaunch.tokenVariable)
        #expect(McpServerLaunch.sessionVariable == MCPLaunch.sessionVariable)
        #expect(McpServerLaunch.agentVariable == MCPLaunch.agentVariable)
        #expect(McpServerLaunch.defaultServerName == "percolator")
        // #478: the tool whose file path counts as touched is the kit's workspace_open.
        #expect(WorkspaceTools.all.contains { $0.name == McpServerLaunch.workspaceOpenTool })
    }

    /// #929 (ADR 0022): agents kept showing an HTML mockup through the file preview, which shows its source, because the
    /// hint sent static files there. The hint and the server instructions now send HTML to `browser_open` `path`.
    @Test func theHintsSendAnHTMLFileToBrowserOpenPathNotTheFilePreview() {
        #expect(McpServerLaunch.browserHint.contains("`browser_open` with its `path`"))
        #expect(!McpServerLaunch.browserHint.contains("for a static file use `workspace_open` kind file"))
        #expect(MCPServer.instructions.contains("browser_open with its path"))
    }

    /// The launch hint names every tool `percolator-mcp` serves (#291), browser first, and a grant carries it.
    @Test func theHintNamesEveryToolTheKitServes() async throws {
        for tool in MCPLaunch.registry.tools {
            #expect(McpServerLaunch.toolsHint.contains("`\(tool.name)`"), "\(tool.name)")
        }
        #expect(McpServerLaunch.toolsHint.hasPrefix(McpServerLaunch.browserHint))
        #expect(McpServerLaunch.toolsHint.contains(McpServerLaunch.simulatorHint))
        #expect(McpServerLaunch.toolsHint.contains(McpServerLaunch.workspaceHint))
        #expect(McpServerLaunch.toolsHint.hasSuffix(McpServerLaunch.diskHint))
        // #67: the etiquette is the MCP server's `instructions` alone (Claude would otherwise read it twice).
        #expect(!McpServerLaunch.toolsHint.contains("reveal it"))
        #expect(!McpServerLaunch.toolsHint.contains(MCPServer.instructions))
        let temp = try TempDir()
        defer { temp.remove() }
        let setup = McpServerSetup(
            tokens: ToolTokenRegistry(), command: URL(fileURLWithPath: "/usr/bin/true"), socket: temp.url.appending(path: "d.sock"),
            configRoot: temp.url.appending(path: "mcp")
        )
        let grant = try #require(await setup.grant(
            session: SessionID(host: ManagerFixture.host, local: "s"), agent: AgentID(host: ManagerFixture.host, local: "a")))
        #expect(grant.launch.hint == McpServerLaunch.toolsHint)
    }

    @Test(.timeLimit(.minutes(1)))
    func everyLaunchGetsItsOwnTokenWhichGoesWithIt() async throws {
        try await Self.withRig { rig in
            let f = rig.f
            // The first process exits after its turn; the second stays.
            try f.fake.enqueue(FakeLine.textTurn(reply: "one") + ["#exit 0"])
            try f.fake.enqueue(FakeLine.textTurn(reply: "two"))
            var events = f.hub.subscribe().makeAsyncIterator()

            try await f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "first"))
            _ = await events.statuses(of: rig.session.id, from: .idle, until: .idle)
            let first = try #require(f.fake.mcpConfigs().first)
            let firstToken = try #require(Self.token(first))
            let firstFile = try #require(Self.configFiles(f.fake).first)
            #expect(Self.server(first)?["command"] == .string("/usr/bin/true"))
            #expect(Self.server(first)?["args"] == .array([]))
            #expect(Self.server(first)?["env"]?[McpServerLaunch.socketVariable] == .string(f.socket.path))
            #expect(Self.server(first)?["env"]?[McpServerLaunch.sessionVariable] == .string(rig.session.id.description))
            #expect(Self.server(first)?["env"]?[McpServerLaunch.agentVariable] == .string(rig.agent.description))
            #expect(URL(fileURLWithPath: firstFile).deletingLastPathComponent().standardizedFileURL == f.paths.mcpRoot.standardizedFileURL)
            // Gone with its process: the token and the file.
            #expect(await TerminalProbe.eventually { await rig.tokens.scope(for: firstToken) == nil })
            #expect(await TerminalProbe.eventually { !FileManager.default.fileExists(atPath: firstFile) })
            // The grant goes before the runner handles the exit; a prompt in between waits for that and launches anew (#401).

            try await f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "second"))
            _ = await events.statuses(of: rig.session.id, from: .idle, until: .idle)
            let second = try #require(f.fake.mcpConfigs().dropFirst().first)
            let secondToken = try #require(Self.token(second))
            let secondFile = try #require(Self.configFiles(f.fake).dropFirst().first)
            #expect(secondToken != firstToken)
            #expect(secondFile != firstFile)
            #expect(await rig.tokens.scope(for: secondToken) == ToolScope(sessionID: rig.session.id, agentID: rig.agent))
            let attributes = try FileManager.default.attributesOfItem(atPath: secondFile)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
            let directory = try FileManager.default.attributesOfItem(atPath: f.paths.mcpRoot.path)
            #expect(directory[.posixPermissions] as? Int == 0o700)

            await f.agents.stop([rig.agent])
            #expect(await TerminalProbe.eventually { await rig.tokens.scope(for: secondToken) == nil })
            #expect(await TerminalProbe.eventually { !FileManager.default.fileExists(atPath: secondFile) })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aLaunchThatNeverSpawnsReleasesItsGrant() async throws {
        let recorder = McpRecorder()
        try await Self.withRig(providers: AgentProviders([CapturingMcpProvider(recorder: recorder)])) { rig in
            let f = rig.f
            // Resolves (it is an executable file) but can't be spawned: its interpreter doesn't exist.
            let unspawnable = f.temp.url.appending(path: "unspawnable")
            try FakeExecutable.install(Data("#!/nonexistent/interpreter\n".utf8), at: unspawnable)
            try ManagerFixture.writeConfig(paths: f.paths, fake: f.fake, claudeHome: f.claudeHome, binaryPath: unspawnable.path)

            let error = await #expect(throws: ProtocolError.self) {
                try await f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "go"))
            }
            #expect(error?.code == .launchFailed)
            let launch = try #require(recorder.launches.first)
            let token = try #require(launch.env[McpServerLaunch.tokenVariable])
            #expect(await rig.tokens.scope(for: token) == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: f.paths.mcpRoot.path).isEmpty)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func archivingTheSessionRevokesItsAgentsTokens() async throws {
        try await Self.withRig { rig in
            let f = rig.f
            try f.fake.enqueue(FakeLine.textTurn(reply: "hi"))
            var events = f.hub.subscribe().makeAsyncIterator()
            try await f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "go"))
            _ = await events.statuses(of: rig.session.id, from: .idle, until: .idle)
            let token = try #require(f.fake.mcpConfigs().first.flatMap(Self.token))
            #expect(await rig.tokens.scope(for: token) != nil)
            // A token minted some other way for the agent goes too (forget revokes by agent).
            let stray = await rig.tokens.mint(scope: ToolScope(sessionID: rig.session.id, agentID: rig.agent))

            _ = try await f.manager.archiveSession(SessionArchiveParams(sessionID: rig.session.id, removeWorktree: false, force: true))
            #expect(await rig.tokens.scope(for: token) == nil)
            #expect(await rig.tokens.scope(for: stray) == nil)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownRevokesEveryToken() async throws {
        try await Self.withRig { rig in
            let f = rig.f
            try f.fake.enqueue(FakeLine.textTurn(reply: "hi"))
            var events = f.hub.subscribe().makeAsyncIterator()
            try await f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "go"))
            _ = await events.statuses(of: rig.session.id, from: .idle, until: .idle)
            let token = try #require(f.fake.mcpConfigs().first.flatMap(Self.token))
            let other = await rig.tokens.mint(scope: ToolScope(sessionID: SessionID(host: ManagerFixture.host, local: "x"), agentID: AgentID(host: ManagerFixture.host, local: "y")))

            await f.agents.shutdown()
            #expect(await rig.tokens.scope(for: token) == nil)
            #expect(await rig.tokens.scope(for: other) == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: f.paths.mcpRoot.path).isEmpty)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theDaemonsStopRevokesItsTokens() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        try await daemon.start()
        let token = await daemon.toolTokens.mint(scope: ToolScope(sessionID: SessionID(host: ManagerFixture.host, local: "s"), agentID: AgentID(host: ManagerFixture.host, local: "a")))
        await daemon.stop()
        #expect(await daemon.toolTokens.scope(for: token) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutTheBinaryAnAgentLaunchesWithoutTheServer() async throws {
        try await Self.withRig(command: nil) { rig in
            let f = rig.f
            try f.fake.enqueue(FakeLine.textTurn(reply: "hi"))
            var events = f.hub.subscribe().makeAsyncIterator()
            try await f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "go"))
            #expect(await events.statuses(of: rig.session.id, from: .idle, until: .idle) == [.running, .idle])
            let arguments = try #require(f.fake.launches().first)
            #expect(!arguments.contains("--mcp-config"))
            #expect(!arguments.contains("--append-system-prompt"))
            #expect(f.fake.mcpConfigs().isEmpty)
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: f.paths.mcpRoot.path)) ?? []).isEmpty)
        }
    }

    @Test func anUnsafeAgentIDGetsNoServerAndNoToken() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let tokens = ToolTokenRegistry()
        let root = temp.url.appending(path: "tmp/mcp", directoryHint: .isDirectory)
        let setup = McpServerSetup(tokens: tokens, command: URL(fileURLWithPath: "/usr/bin/true"), socket: temp.url.appending(path: "d.sock"), configRoot: root)
        let session = SessionID(host: ManagerFixture.host, local: "s")
        for bad in ["../evil", "a/b", ".hidden", ""] {
            #expect(await setup.grant(session: session, agent: AgentID(host: ManagerFixture.host, local: bad)) == nil)
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
        let grant = try #require(await setup.grant(session: session, agent: AgentID(host: ManagerFixture.host, local: "a1")))
        #expect(grant.launch.configFile.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL)
        #expect(grant.launch.configFile.lastPathComponent.hasPrefix("a1-"))
        #expect(grant.launch.env[McpServerLaunch.tokenVariable] == grant.token)
        #expect(await tokens.scope(for: grant.token) == ToolScope(sessionID: session, agentID: AgentID(host: ManagerFixture.host, local: "a1")))
        try Data("{}".utf8).write(to: grant.launch.configFile)
        await grant.release()
        #expect(await tokens.scope(for: grant.token) == nil)
        #expect(!FileManager.default.fileExists(atPath: grant.launch.configFile.path))
    }

    @Test func startupSweepsLeftoversAndMakesTheDirectoryPrivate() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let root = temp.url.appending(path: "tmp/mcp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try Data("{}".utf8).write(to: root.appending(path: "a1-dead.json"))
        try FileManager.default.createDirectory(at: root.appending(path: "junk"), withIntermediateDirectories: true)
        try McpServerSetup.sweep(root)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        #expect(try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int == 0o700)
    }

    @Test(.timeLimit(.minutes(1)))
    func theDaemonSweepsAtStartup() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: paths.mcpRoot, withIntermediateDirectories: true)
        let leftover = paths.mcpRoot.appending(path: "a1-dead.json")
        try Data("{}".utf8).write(to: leftover)
        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
        await daemon.stop()
    }

    // MARK: hand-off

    /// Whether `launch`'s token is live and its config file on disk (both or neither, once settled).
    static func isLive(_ launch: McpServerLaunch, in rig: Rig) async -> Bool {
        guard let token = launch.env[McpServerLaunch.tokenVariable] else { return false }
        return await rig.tokens.scope(for: token) != nil && FileManager.default.fileExists(atPath: launch.configFile.path)
    }

    static func isGone(_ launch: McpServerLaunch, in rig: Rig) async -> Bool {
        guard let token = launch.env[McpServerLaunch.tokenVariable] else { return false }
        return await rig.tokens.scope(for: token) == nil && !FileManager.default.fileExists(atPath: launch.configFile.path)
    }

    @Test(.timeLimit(.minutes(1)))
    func theHandoffsGrantLivesUntilTheAgentReturns() async throws {
        let recorder = McpRecorder()
        try await Self.withRig(providers: AgentProviders([CapturingMcpProvider(recorder: recorder)])) { rig in
            let idle = try await idleAgent(rig.f)
            _ = try await handOff(rig.f, idle.agent)
            let tui = try #require(recorder.terminals.first)
            #expect(await rig.tokens.scope(for: tui.env[McpServerLaunch.tokenVariable] ?? "") == ToolScope(sessionID: idle.session.id, agentID: idle.agent))
            #expect(await Self.isLive(tui, in: rig))

            _ = try await rig.f.manager.returnAgentToRendered(AgentTarget(agentID: idle.agent))
            #expect(await Self.isGone(tui, in: rig))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theHandoffsGrantGoesWhenTheTuiExitsByItself() async throws {
        let recorder = McpRecorder()
        try await Self.withRig(providers: AgentProviders([CapturingMcpProvider(recorder: recorder)])) { rig in
            let f = rig.f
            let idle = try await idleAgent(f)
            await f.manager.installTerminalHooks()
            let info = try await handOff(f, idle.agent)
            let tui = try #require(recorder.terminals.first)
            #expect(await Self.isLive(tui, in: rig))

            #expect(await TerminalProbe.eventually { await f.terminals.write(Data("exit 0\n".utf8), to: info.id) })
            #expect(await TerminalProbe.eventually { await f.store.session(idle.session.id)?.agents[0].mode == .rendered })
            #expect(await TerminalProbe.eventually { await Self.isGone(tui, in: rig) })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func restartingTheTuiReplacesItsGrant() async throws {
        let recorder = McpRecorder()
        try await Self.withRig(providers: AgentProviders([CapturingMcpProvider(recorder: recorder)])) { rig in
            let f = rig.f
            let idle = try await idleAgent(f)
            // The restart rebuilds the command as the daemon does; no exit handler, so the exited TUI stays handed off.
            await f.terminals.setAgentCommandProvider { [agents = f.agents] agentID, session, project in
                let agent = try #require(session.agents.first { $0.id == agentID })
                return try await agents.terminalCommand(for: agent, in: session, project: project)
            }
            let info = try await handOff(f, idle.agent)
            let first = try #require(recorder.terminals.first)
            #expect(await TerminalProbe.eventually { await f.terminals.write(Data("exit 0\n".utf8), to: info.id) })
            #expect(await TerminalProbe.eventually { await f.store.session(idle.session.id)?.terminals.first?.state == .exited })

            _ = try await f.manager.restartTerminal(TerminalRestartParams(terminalID: info.id, cols: 80, rows: 24))
            let second = try #require(recorder.terminals.dropFirst().first)
            #expect(second.env[McpServerLaunch.tokenVariable] != first.env[McpServerLaunch.tokenVariable])
            #expect(await Self.isGone(first, in: rig))
            #expect(await Self.isLive(second, in: rig))

            _ = try await f.manager.returnAgentToRendered(AgentTarget(agentID: idle.agent))
            #expect(await Self.isGone(second, in: rig))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aProviderRefusingTheTuiReleasesItsGrant() async throws {
        let recorder = McpRecorder()
        try await Self.withRig(providers: AgentProviders([CapturingMcpProvider(recorder: recorder, refusesTerminal: true)])) { rig in
            let idle = try await idleAgent(rig.f)
            let error = await #expect(throws: ProtocolError.self) { try await handOff(rig.f, idle.agent) }
            #expect(error?.code == .invalidRequest)
            let tui = try #require(recorder.terminals.first)
            #expect(await Self.isGone(tui, in: rig))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aHandoffRefusedForARunningTurnReleasesItsGrant() async throws {
        let recorder = McpRecorder()
        try await Self.withRig(providers: AgentProviders([CapturingMcpProvider(recorder: recorder)])) { rig in
            let f = rig.f
            let idle = try await idleAgent(f)
            try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("partial", messageID: "msg_9"), "#hang"])
            var events = f.hub.subscribe().makeAsyncIterator()
            try await f.manager.prompt(AgentPromptParams(agentID: idle.agent, text: "long task"))
            _ = await events.statuses(of: idle.session.id, from: .idle, until: .running)

            let refused = await #expect(throws: ProtocolError.self) { try await handOff(f, idle.agent) }
            #expect(refused?.code == .turnActive)
            let tui = try #require(recorder.terminals.first)
            #expect(await Self.isGone(tui, in: rig))
            await f.agents.stop([idle.agent])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aHandoffThatCantBeSavedReleasesItsGrant() async throws {
        let recorder = McpRecorder()
        try await Self.withRig(providers: AgentProviders([CapturingMcpProvider(recorder: recorder)])) { rig in
            let f = rig.f
            let idle = try await idleAgent(f)
            // A read-only project directory makes the mode change's save fail.
            let directory = f.paths.projectDirectory(idle.session.projectID)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }

            let refused = await #expect(throws: ProtocolError.self) { try await handOff(f, idle.agent) }
            #expect(refused?.code == .internalError)
            let tui = try #require(recorder.terminals.first)
            #expect(await Self.isGone(tui, in: rig))
        }
    }

    // MARK: end to end

    /// Runs `command` with `environment` as Claude would, sends `requests` (JSON-RPC lines), closes its input and returns
    /// its answers.
    static func runServer(_ command: String, environment: [String: String], requests: [String]) async throws -> [JSONValue] {
        // Off the cooperative pool, ended by the time limit (#461).
        let output = try await TestProcess.run(URL(fileURLWithPath: command), environment: environment,
                                               input: Data((requests.joined(separator: "\n") + "\n").utf8)).output
        return output.split(separator: 0x0A).compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0)) }
    }

    static func openRequests(_ url: String) -> [String] {
        [
            #"{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}}"#,
            #"{"jsonrpc": "2.0", "method": "notifications/initialized"}"#,
            #"{"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "browser_open", "arguments": {"url": "\#(url)"}}}"#,
        ]
    }

    @Test(.timeLimit(.minutes(1)))
    func anAgentsBrowserOpenReachesItsSessionsLayout() async throws {
        let executable = try #require(BrowserToolsTests.executable(), "percolator-mcp isn't built next to the test bundle")
        try await Self.withRig(command: executable) { rig in
            let f = rig.f
            let other = try await f.rootSession(named: "other")
            let input = #"{"url":"https://example.com/"}"#
            try f.fake.enqueue([
                "#await", FakeLine.initialize(), FakeLine.toolUse(id: "tu1", name: "mcp__percolator__browser_open", input: input),
                "#waitfile mcp-done", FakeLine.toolResult(toolUseID: "tu1", content: "Opened"), FakeLine.text("Look"), FakeLine.result("Look"),
            ])
            var events = f.hub.subscribe().makeAsyncIterator()
            try await f.manager.prompt(AgentPromptParams(agentID: rig.agent, text: "show me"))
            #expect(await TerminalProbe.eventually { !f.fake.mcpConfigs().isEmpty })
            // What the daemon told Claude: Claude starts exactly this command with exactly this environment.
            let server = try #require(f.fake.mcpConfigs().first.flatMap(Self.server))
            let command = try #require(server["command"]?.stringValue)
            #expect(command == executable.path)
            let envObject = try #require(server["env"]?.objectValue)
            let environment = envObject.compactMapValues { $0.stringValue }

            let answers = try await Self.runServer(command, environment: environment, requests: Self.openRequests("https://example.com/"))
            let result = try #require(answers.last?["result"])
            #expect(result["isError"] == .bool(false), "\(result)")
            let tabs = try #require(await f.store.session(rig.session.id)?.browserTabs)
            #expect(tabs.map(\.url) == ["https://example.com/"])
            #expect(await f.store.session(rig.session.id)?.layout?.region(of: .browser(try #require(tabs.first).id)) != nil)

            // The same token presented for another session is refused there.
            var elsewhere = environment
            elsewhere[McpServerLaunch.sessionVariable] = other.id.description
            let refused = try await Self.runServer(command, environment: elsewhere, requests: Self.openRequests("https://example.org/"))
            #expect(refused.last?["result"]?["isError"] == .bool(true))
            #expect(await f.store.session(other.id)?.browserTabs == nil)

            try f.fake.touch("mcp-done")
            // From idle: the session's first upsert after the subscription is still idle (before the turn started), so a
            // wait from `.running` ended there at once and read the conversation before the turn ran (#472).
            _ = await events.statuses(of: rig.session.id, from: .idle, until: .idle)
            let toolNames = await f.agents.conversation(of: rig.agent).items.flatMap { item -> [String] in
                guard case .assistant(let message) = item else { return [] }
                return message.blocks.compactMap { block in if case .toolUse(let use) = block { use.name } else { nil } }
            }
            #expect(toolNames == ["mcp__percolator__browser_open"])
        }
    }
}

/// The `mcp` each structured launch and each hand-off command was given, in order.
final class McpRecorder: Sendable {
    private let state = Mutex<(launches: [McpServerLaunch], terminals: [McpServerLaunch])>(([], []))
    func addLaunch(_ mcp: McpServerLaunch?) { if let mcp { state.withLock { $0.launches.append(mcp) } } }
    func addTerminal(_ mcp: McpServerLaunch?) { if let mcp { state.withLock { $0.terminals.append(mcp) } } }
    var launches: [McpServerLaunch] { state.withLock { $0.launches } }
    var terminals: [McpServerLaunch] { state.withLock { $0.terminals } }
}

/// Claude, recording the MCP launches it is given; `refusesTerminal` makes it refuse every hand-off command (after
/// recording what it was given), as a provider that can't resume an id would.
private struct CapturingMcpProvider: AgentProvider {
    let recorder: McpRecorder
    var refusesTerminal = false
    private let claude = ClaudeProvider()

    init(recorder: McpRecorder, refusesTerminal: Bool = false) {
        self.recorder = recorder
        self.refusesTerminal = refusesTerminal
    }

    var id: ProviderID { .claude }
    func info(config: ResolvedConfig, environment: [String: String]) async -> ProviderInfo {
        await claude.info(config: config, environment: environment)
    }
    func resolveBinary(config: ResolvedConfig, environment: [String: String]) -> URL? { claude.resolveBinary(config: config, environment: environment) }
    var missingBinaryMessage: String { claude.missingBinaryMessage }
    func launchEnvironment(base: [String: String], config: ResolvedConfig, accountOverlay: [String: String]) -> [String: String] {
        claude.launchEnvironment(base: base, config: config, accountOverlay: accountOverlay)
    }

    func launch( // swiftlint:disable:this function_parameter_count - the launch seam: one value per input (#258 added `mcp`)
        binary: URL, conversation: ConversationStart, config: ResolvedConfig, settings: AgentSettings?, projectPath: String,
        workspace: URL, baseEnvironment: [String: String], accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> ProcessConfiguration {
        recorder.addLaunch(mcp)
        return claude.launch(
            binary: binary, conversation: conversation, config: config, settings: settings, projectPath: projectPath,
            workspace: workspace, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay, mcp: mcp
        )
    }

    func makeConnection() -> any ProviderConnection { claude.makeConnection() }
    func isValidConversationID(_ id: String) -> Bool { claude.isValidConversationID(id) }
    var mintsConversationID: Bool { claude.mintsConversationID }
    func terminalProgram(
        binary: URL, conversationID: String, config: ResolvedConfig, settings: AgentSettings?, projectPath: String, workspace: URL,
        accountOverlay: [String: String], mcp: McpServerLaunch?
    ) -> TerminalProgram? {
        recorder.addTerminal(mcp)
        guard !refusesTerminal else { return nil }
        return claude.terminalProgram(
            binary: binary, conversationID: conversationID, config: config, settings: settings, projectPath: projectPath, workspace: workspace,
            accountOverlay: accountOverlay, mcp: mcp
        )
    }

    func rebuildHistory(conversationID: String, context: HistoryContext, byteBudget: Int) async -> RebuiltHistory? {
        await claude.rebuildHistory(conversationID: conversationID, context: context, byteBudget: byteBudget)
    }

    func makeMirror(
        conversationID: String, context: HistoryContext, interval: Duration, publish: @escaping @Sendable (AgentEvent) -> Void
    ) async -> any HistoryMirror {
        await claude.makeMirror(conversationID: conversationID, context: context, interval: interval, publish: publish)
    }

    func conversationsCreated(since: Date, excluding: Set<String>, context: HistoryContext) async -> [String] {
        await claude.conversationsCreated(since: since, excluding: excluding, context: context)
    }

    func hasConversation(_ conversationID: String, context: HistoryContext, searchAllFolders: Bool) async -> Bool {
        await claude.hasConversation(conversationID, context: context, searchAllFolders: searchAllFolders)
    }

    func probeConfiguration(
        binary: URL, config: ResolvedConfig, baseEnvironment: [String: String], accountOverlay: [String: String], home: URL
    ) -> ProcessConfiguration {
        claude.probeConfiguration(binary: binary, config: config, baseEnvironment: baseEnvironment, accountOverlay: accountOverlay, home: home)
    }

    func probe(_ configuration: ProcessConfiguration, timeout: Duration, registry: ProcessGroupRegistry) async -> CatalogProbeResult? {
        await claude.probe(configuration, timeout: timeout, registry: registry)
    }

    func accountOverlay(for account: AccountID?, store: AccountStore) async throws -> [String: String] {
        try await claude.accountOverlay(for: account, store: store)
    }
    func clearingInheritedAccount(_ environment: [String: String], accountsRoot: URL) -> [String: String] {
        claude.clearingInheritedAccount(environment, accountsRoot: accountsRoot)
    }

    var strippedVariables: Set<String> { claude.strippedVariables }
    var authStatusArguments: [String] { claude.authStatusArguments }
    func authStatus(_ data: Data) -> AccountAuthStatus { claude.authStatus(data) }
    func identity(fromConfigDirectory directory: URL) -> AccountIdentity? { claude.identity(fromConfigDirectory: directory) }
}
