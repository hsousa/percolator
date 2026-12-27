import Foundation
import Testing
import PercolatorProtocol
import PercolatorStore
import PercolatorClient
@testable import PercolatorCore

/// The provider surface of a real daemon over its socket (#220): what a client sees in the Welcome, the refusal of an
/// unknown provider, and the legacy files (conversation keys, cache, project slash commands) read as Claude's.
@Suite(.serialized, .timeLimit(.minutes(1))) struct DaemonProviderWireTests {
    private struct Rig {
        let temp: TempDir
        let paths: PercolatorPaths
        let environment: [String: String]

        func daemon() async throws -> Daemon {
            let environment = environment
            let daemon = try await Daemon(paths: paths, version: "test", environment: { environment })
            try await daemon.start()
            return daemon
        }
    }

    private func rig() throws -> Rig {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let path = try StubClaude.path(in: temp.url)
        return Rig(temp: temp, paths: paths, environment: ["PATH": path, "HOME": temp.url.path])
    }

    private func folder(_ name: String, in temp: TempDir) throws -> String {
        let url = temp.url.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    private func rewrite(_ json: String, _ change: (inout [String: Any]) -> Void) throws -> String {
        var object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        change(&object)
        return try #require(String(data: try JSONSerialization.data(withJSONObject: object), encoding: .utf8))
    }

    @Test(.timeLimit(.minutes(1)))
    func theWelcomeCarriesClaudesInfoWithItsModesAndEfforts() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let daemon = try await r.daemon()
        defer { await daemon.stop() }
        let (client, welcome) = try await DaemonClient.connect(socketPath: r.paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        let claude = try #require(welcome.snapshot.providers.first)
        #expect(welcome.snapshot.providers.map(\.id) == [.claude, .codex])
        #expect(claude.available)
        #expect(claude.permissionModes.map(\.value) == AgentSettings.permissionModes)
        #expect(claude.effortLevels == AgentSettings.effortLevels)
        #expect(claude.permissionModes.first { $0.value == "bypassPermissions" }?.dangerous == true)
    }

    /// A login shell that never answers delays neither the start nor a welcome: both use the environment known now.
    @Test(.timeLimit(.minutes(1)))
    func aShellCaptureThatNeverEndsDelaysNeitherStartNorWelcome() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let start = ContinuousClock.now
        let daemon = try await Daemon(
            paths: r.paths, version: "test",
            environment: {
                try? await Task.sleep(for: .seconds(3600))
                return [:]
            },
            knownEnvironment: { KnownEnvironment(environment: ["PATH": "/nonexistent-bin"], isCurrent: false) },
            terminalShell: nil, registry: ProcessGroupRegistry()
        )
        try await daemon.start()
        defer { await daemon.stop() }
        let (client, welcome) = try await DaemonClient.connect(socketPath: r.paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        #expect(ContinuousClock.now - start < TestTiming.prompt)
        #expect(welcome.snapshot.providers.map(\.id) == [.claude, .codex])
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownProviderIsRefusedOverTheWireAndCreatesNothing() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let daemon = try await r.daemon()
        defer { await daemon.stop() }
        let (client, _) = try await DaemonClient.connect(socketPath: r.paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: try folder("notes", in: r.temp)))) else {
            Issue.record("expected project"); return
        }
        var create = SessionCreateParams(projectID: project.id, name: "Nope", workspace: .root)
        create.provider = "from-the-future"
        guard case let .failure(error) = try await client.request(.sessionCreate(create)) else {
            Issue.record("expected providerUnavailable"); return
        }
        #expect(error.code == .providerUnavailable)
        let (other, welcome) = try await DaemonClient.connect(socketPath: r.paths.socket, clientKind: .test)
        defer { Task { await other.close() } }
        #expect(welcome.snapshot.sessions.map(\.id) == welcome.snapshot.projects.compactMap(\.workspaceSessionID), "no session was made")
    }

    /// A daemon started from a Codex account's terminal (an inherited `CODEX_HOME` under its accounts root) runs a
    /// default-account Codex agent under the System home, not that account's.
    @Test(.timeLimit(.minutes(1)))
    func anInheritedCodexHomeUnderTheAccountsRootNeverReachesADefaultAccountAgent() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let codex = try FakeCodex.make(in: r.temp.url)
        try codex.enqueue(fixture: "turn")
        let config = #"{"codex": {"binaryPath": "\#(codex.executable.path)"}, "env": {"FAKE_CODEX_DIR": "\#(codex.directory.path)"}}"#
        try config.write(to: r.paths.configFile, atomically: true, encoding: .utf8)
        var environment = r.environment
        environment["CODEX_HOME"] = r.paths.accountsRoot.appending(path: "codex/inherited").path
        let daemon = try await Daemon(paths: r.paths, version: "test", environment: { [environment] in environment })
        try await daemon.start()
        defer { await daemon.stop() }
        let (client, _) = try await DaemonClient.connect(socketPath: r.paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: try folder("notes", in: r.temp)))) else {
            Issue.record("expected project"); return
        }
        var create = SessionCreateParams(projectID: project.id, name: "Codex", workspace: .root)
        create.provider = .codex
        guard case let .sessionCreated(created) = try await client.request(.sessionCreate(create)) else {
            Issue.record("expected session"); return
        }
        _ = try await client.request(.agentPrompt(AgentPromptParams(agentID: created.session.agents[0].id, text: "hi")))
        #expect(await TerminalProbe.eventually { codex.launchCodexHomes().count == 1 })
        // ADR 0054: the System home, never the inherited account's.
        #expect(codex.launchCodexHomes() == [r.paths.accountsRoot.appending(path: "codex/default").path])
    }

    /// ADR 0054: a daemon given the person's home moves a known System conversation's rollout into the System home at
    /// start, before serving; one given none (every test daemon) never touches it.
    @Test(.timeLimit(.minutes(1)))
    func aStartingDaemonMovesKnownConversationsOutOfTheRealHomeOnlyWhenGivenIt() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let codex = try FakeCodex.make(in: r.temp.url)
        try codex.enqueue(fixture: "turn")
        let config = #"{"codex": {"binaryPath": "\#(codex.executable.path)"}, "env": {"FAKE_CODEX_DIR": "\#(codex.directory.path)"}}"#
        try config.write(to: r.paths.configFile, atomically: true, encoding: .utf8)
        let environment = r.environment
        let first = try await Daemon(paths: r.paths, version: "test", environment: { environment })
        try await first.start()
        let (client, _) = try await DaemonClient.connect(socketPath: r.paths.socket, clientKind: .test)
        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: try folder("notes", in: r.temp)))) else {
            Issue.record("expected project"); return
        }
        var create = SessionCreateParams(projectID: project.id, name: "Codex", workspace: .root)
        create.provider = .codex
        guard case let .sessionCreated(created) = try await client.request(.sessionCreate(create)) else {
            Issue.record("expected session"); return
        }
        _ = try await client.request(.agentPrompt(AgentPromptParams(agentID: created.session.agents[0].id, text: "hi")))
        let thread = "01a193b7-73e8-7571-9618-9f7a629b8716"
        #expect(await TerminalProbe.eventually { await first.manager.store.session(created.session.id)?.agents.first?.conversationID == thread })
        await client.close()
        await first.stop()

        let realHome = r.temp.url.appending(path: "person", directoryHint: .isDirectory)
        let relative = "sessions/2026/10/31/rollout-2026-10-31T20-47-16-\(thread).jsonl"
        let source = realHome.appending(path: ".codex/\(relative)")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("rollout".utf8).write(to: source)

        let untouched = try await Daemon(paths: r.paths, version: "test", environment: { environment })
        try await untouched.start()
        await untouched.stop()
        #expect(FileManager.default.fileExists(atPath: source.path), "no home given: nothing moves")

        let mover = try await Daemon(paths: r.paths, version: "test", environment: { environment }, conversationMoveHome: realHome)
        try await mover.start()
        await mover.stop()
        let target = r.paths.accountsRoot.appending(path: "codex/default/\(relative)")
        #expect(FileManager.default.contents(atPath: target.path) == Data("rollout".utf8))
        #expect(!FileManager.default.fileExists(atPath: source.path))
    }

    @Test func theConversationMoveRunsOnlyOnTheDefaultHome() {
        #expect(ConversationMoveSwitch.userHome(environment: [:])?.path == NSHomeDirectory())
        #expect(ConversationMoveSwitch.userHome(environment: ["PERCOLATOR_HOME": ""])?.path == NSHomeDirectory())
        #expect(ConversationMoveSwitch.userHome(environment: ["PERCOLATOR_HOME": "/tmp/fixture"]) == nil)
    }

    /// The daemon wires Codex's ChatGPT sign-in (#225): a Codex account's `account.login` runs `codex app-server` under
    /// its `CODEX_HOME` (with the global config's `env`), answers Codex's link, and its cancel reaches Codex.
    @Test(.timeLimit(.minutes(1)))
    func aCodexAccountSignsInThroughTheDaemonsCodexRunner() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let codex = try FakeCodex.make(in: r.temp.url)
        try codex.enqueue(try CodexLoginScript.started() + CodexLoginScript.cancelAnswered)
        let config = #"{"codex": {"binaryPath": "\#(codex.executable.path)"}, "env": {"FAKE_CODEX_DIR": "\#(codex.directory.path)"}}"#
        try config.write(to: r.paths.configFile, atomically: true, encoding: .utf8)
        let daemon = try await r.daemon()
        defer { await daemon.stop() }
        let (client, _) = try await DaemonClient.connect(socketPath: r.paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        guard case let .account(account) = try await client.request(.accountCreate(AccountCreateParams(label: "Work", provider: .codex))) else {
            Issue.record("expected an account"); return
        }
        guard case let .accountLoginURL(link) = try await client.request(.accountLogin(AccountLoginParams(accountID: account.id, isNewAccount: false))) else {
            Issue.record("expected a sign-in link"); return
        }
        #expect(link == CodexLoginScript.url)
        let home = r.paths.accountsRoot.appending(path: "codex/\(account.id)", directoryHint: .isDirectory).standardizedFileURL.path
        #expect(codex.launchCodexHomes().compactMap { $0 }.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == [home])
        guard case let .failure(refused) = try await client.request(.accountLoginSubmitCode(AccountLoginCodeParams(accountID: account.id, code: "abc"))) else {
            Issue.record("expected a refusal"); return
        }
        #expect(refused.code == .invalidRequest)
        guard case .accepted = try await client.request(.accountLoginCancel(AccountTarget(accountID: account.id))) else {
            Issue.record("expected the cancel to go through"); return
        }
        #expect(codex.sentMethods().contains(CodexWire.accountLoginCancel))
        #expect(await TerminalProbe.eventually { codex.launchHasExited(0) })
    }

    @Test(.timeLimit(.minutes(1)))
    func legacyConversationKeysOnDiskShowAsNeutralFieldsInTheSnapshot() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        var daemon = try await r.daemon()
        let (client, _) = try await DaemonClient.connect(socketPath: r.paths.socket, clientKind: .test)
        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: try folder("notes", in: r.temp)))) else {
            Issue.record("expected project"); await daemon.stop(); return
        }
        let create = SessionCreateParams(projectID: project.id, name: "Work", workspace: .root)
        guard case let .sessionCreated(created) = try await client.request(.sessionCreate(create)) else {
            Issue.record("expected session"); await daemon.stop(); return
        }
        #expect(created.session.agents.first?.provider == ProviderID.claude)
        await client.close()
        await daemon.stop()

        let work = try #require(try StateRows.sessions(r.paths).first { $0.name == "Work" })
        let stored = try #require(try StateRows.sessionJSON(r.paths, work.id))
        let edited = try rewrite(stored) { object in
            var agents = object["agents"] as? [[String: Any]] ?? []
            agents[0]["conversationID"] = nil
            agents[0]["previousConversationIDs"] = nil
            agents[0]["claudeSessionID"] = "conv-1"
            agents[0]["previousClaudeSessionIDs"] = ["conv-0"]
            object["agents"] = agents
        }
        try StateRows.seedRaw(
            r.paths, session: (id: work.id.description, projectID: work.projectID.description, json: edited)
        )

        daemon = try await r.daemon()
        defer { await daemon.stop() }
        let (again, welcome) = try await DaemonClient.connect(socketPath: r.paths.socket, clientKind: .test)
        defer { Task { await again.close() } }
        let agent = try #require(welcome.snapshot.sessions.first { $0.name == "Work" }?.agents.first)
        #expect(agent.conversationID == "conv-1")
        #expect(agent.previousConversationIDs == ["conv-0"])
        #expect(agent.provider == ProviderID.claude)
    }

    @Test(.timeLimit(.minutes(1)))
    func storedCacheRowsShowInTheWelcomeAsClaudesCatalogAndCommands() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        let database = try testDatabase(in: r.paths.root)
        try seedRow(database, .hostCache, owner: "catalog", id: "claude", #"[{"value":"old-model","displayName":"Old"}]"#)
        try seedRow(database, .hostCache, owner: "slashCommands", id: "claude", #"["old-cmd"]"#)
        try database.close()
        let daemon = try await r.daemon()
        defer { await daemon.stop() }
        let (client, welcome) = try await DaemonClient.connect(socketPath: r.paths.socket, clientKind: .test)
        defer { Task { await client.close() } }
        #expect(welcome.snapshot.modelCatalogs[.claude]?.map(\.value) == ["old-model"])
        #expect(welcome.snapshot.slashCommands[.claude] == ["old-cmd"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aLegacyProjectSlashCommandArrayLoadsAsClaudes() async throws {
        let r = try rig()
        defer { r.temp.remove() }
        var daemon = try await r.daemon()
        let (client, _) = try await DaemonClient.connect(socketPath: r.paths.socket, clientKind: .test)
        guard case let .project(project) = try await client.request(.projectAdd(ProjectAddParams(path: try folder("notes", in: r.temp)))) else {
            Issue.record("expected project"); await daemon.stop(); return
        }
        await client.close()
        await daemon.stop()

        let stored = try #require(try StateRows.projects(r.paths).first { $0.id == project.id })
        let encoder = PercolatorJSON.encoder()
        let edited = try rewrite(String(decoding: encoder.encode(stored), as: UTF8.self)) { object in
            object["slashCommands"] = ["deploy", "review"]
        }
        try StateRows.seedRaw(r.paths, project: (id: project.id.description, json: edited))

        daemon = try await r.daemon()
        defer { await daemon.stop() }
        let (again, welcome) = try await DaemonClient.connect(socketPath: r.paths.socket, clientKind: .test)
        defer { Task { await again.close() } }
        #expect(welcome.snapshot.projects.first?.slashCommands == [.claude: ["deploy", "review"]])
    }
}
