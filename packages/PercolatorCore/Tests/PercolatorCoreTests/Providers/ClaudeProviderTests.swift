import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `ClaudeProvider` only forwards: each member gives exactly what the Claude static it wraps gives.
@Suite(.timeLimit(.minutes(1))) struct ClaudeProviderTests {
    let provider = ClaudeProvider()
    static let id = "00000000-0000-4000-8000-000000000001"

    private func config(_ json: String) throws -> ResolvedConfig {
        ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data(json.utf8)))
    }

    private func executable(in temp: TempDir) throws -> URL {
        let bin = temp.url.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let claude = bin.appending(path: "claude")
        try FakeExecutable.install("#!/bin/sh\n", at: claude)
        return claude
    }

    @Test func itIsClaude() {
        #expect(provider.id == .claude)
        #expect(provider.strippedVariables == ClaudeLaunch.strippedVariables)
        #expect(provider.missingBinaryMessage == "Can't find claude; set claude.binaryPath in ~/.percolator/config.json")
    }

    @Test func theInfoCarriesClaudesUsageURL() async throws {
        let info = await provider.info(config: try config("{}"), environment: [:])
        #expect(info.usageURL == URL(string: "https://claude.ai/settings/usage"))
        #expect(info.icon == "claude")
    }

    @Test func claudeCanFork() async throws {
        #expect(await provider.info(config: try config("{}"), environment: [:]).fork)
    }

    // MARK: Launch

    @Test func theBinaryResolvesLikeClaudeLaunch() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let claude = try executable(in: temp)
        let bin = claude.deletingLastPathComponent().path
        let cases: [(String?, [String: String])] = [
            (nil, ["PATH": "/nope:\(bin)"]), (claude.path, [:]), ("/nope/claude", ["PATH": bin]), (nil, ["PATH": "/nope"]),
            ("bin/claude", ["PATH": bin]), ("", ["PATH": bin]), (nil, [:]),
        ]
        for (configured, environment) in cases {
            var config = try config("{}")
            config.claudeBinaryPath = configured
            #expect(provider.resolveBinary(config: config, environment: environment)
                == ClaudeLaunch.resolveBinary(configured: configured, environment: environment), "\(String(describing: configured))")
        }
        var config = try config("{}")
        config.claudeBinaryPath = claude.path
        #expect(provider.resolveBinary(config: config, environment: [:])?.path == claude.path)
        config.claudeBinaryPath = "/nope/claude"
        #expect(provider.resolveBinary(config: config, environment: ["PATH": bin]) == nil)
    }

    @Test func theEnvironmentLayersShellThenOverlayThenEnvThenAgentEnv() throws {
        let config = try config(#"{"env": {"B": "env", "C": "env"}, "agent": {"env": {"C": "agent"}}}"#)
        let base = ["A": "shell", "B": "shell", "C": "shell", "D": "shell", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli"]
        let overlay = ["A": "overlay", "B": "overlay", "C": "overlay"]
        let environment = provider.launchEnvironment(base: base, config: config, accountOverlay: overlay)
        #expect(environment == ClaudeLaunch.environment(base: base, config: config, accountOverlay: overlay))
        #expect(environment == ["A": "overlay", "B": "env", "C": "agent", "D": "shell", "CLAUDE_CODE_ENABLE_TODO_TOOLS": "1"])
        #expect(provider.launchEnvironment(base: ["CLAUDE_CODE_ENABLE_TODO_TOOLS": "0"], config: try self.config("{}"), accountOverlay: [:])
            == ClaudeLaunch.environment(base: ["CLAUDE_CODE_ENABLE_TODO_TOOLS": "0"], config: try self.config("{}")))
    }

    @Test func launchEqualsClaudeLaunch() throws {
        let config = try config(#"""
        {"env": {"A": "config"}, "agent": {"model": "opus", "permissionMode": "acceptEdits", "appendSystemPrompt": "be brief"},
         "claude": {"settings": {"/code": "/settings/personal.json"}}}
        """#)
        let settings = AgentSettings(model: "sonnet", effort: "high", permissionMode: "bypassPermissions")
        for resume in [false, true] {
            for picked in [nil, settings] {
                let base = ["PATH": "/bin", "CLAUDECODE": "1"]
                let overlay = [AccountEnvironment.configVariable: "/accounts/work/config"]
                let viaProvider = provider.launch(
                    binary: URL(fileURLWithPath: "/bin/claude"), conversation: resume ? .resume(Self.id) : .new(id: Self.id), config: config,
                    settings: picked,
                    projectPath: "/code/app", workspace: URL(fileURLWithPath: "/worktrees/app"), baseEnvironment: base, accountOverlay: overlay, mcp: nil
                )
                let direct = ClaudeLaunch.configuration(
                    binary: URL(fileURLWithPath: "/bin/claude"), conversationID: Self.id, resume: resume, config: config, settings: picked,
                    projectPath: "/code/app", workspace: URL(fileURLWithPath: "/worktrees/app"), baseEnvironment: base, accountOverlay: overlay
                )
                #expect(viaProvider == direct)
            }
        }
    }

    @Test func anInvalidConversationIDStartsAFreshOne() throws {
        let config = try config("{}")
        for bad in ["", "abc", "--evil", "../../etc/passwd"] {
            let launch = provider.launch(
                binary: URL(fileURLWithPath: "/bin/claude"), conversation: .resume(bad), config: config, settings: nil,
                projectPath: "/p", workspace: URL(fileURLWithPath: "/p"), baseEnvironment: [:], accountOverlay: [:], mcp: nil
            )
            let tail = Array(launch.arguments.suffix(2))
            #expect(tail[0] == "--session-id")
            #expect(ClaudeLaunch.isValidSessionID(tail[1]))
            #expect(!launch.arguments.contains(bad) && !launch.arguments.contains("--resume"))
        }
    }

    @Test func conversationIDsAreValidatedLikeClaudeLaunch() {
        let ids = [
            Self.id, "00000000-0000-4000-8000-00000000000A", UUID().uuidString, UUID().uuidString.lowercased(), "", "abc", "--evil",
            "../../etc/passwd", "00000000-0000-4000-8000-00000000000g", "00000000-0000-4000-8000-0000000000011",
        ]
        for id in ids {
            #expect(provider.isValidConversationID(id) == ClaudeLaunch.isValidSessionID(id), "\(id)")
        }
        #expect(!provider.isValidConversationID(""))
        #expect(!provider.isValidConversationID("abc"))
    }

    @Test func theTerminalProgramResumesWithTheConfiguredFlags() throws {
        let config = try config(#"{"agent": {"model": "opus", "appendSystemPrompt": "be brief"}}"#)
        let settings = AgentSettings(model: "sonnet", effort: "low", permissionMode: "plan")
        let overlay = [AccountEnvironment.configVariable: "/accounts/work/config"]
        for picked in [nil, settings] {
            let program = provider.terminalProgram(
                binary: URL(fileURLWithPath: "/bin/claude"), conversationID: Self.id, config: config, settings: picked, projectPath: "/code/app", workspace: URL(fileURLWithPath: "/p"),
                accountOverlay: overlay, mcp: nil
            )
            let arguments = ClaudeLaunch.terminalArguments(conversationID: Self.id, config: config, settings: picked, projectPath: "/code/app", workspace: URL(fileURLWithPath: "/code/app"))
            #expect(program == TerminalProgram(
                executable: URL(fileURLWithPath: "/bin/claude"), arguments: arguments, accountOverlay: overlay,
                strippedVariables: ClaudeLaunch.strippedVariables
            ))
        }
        for bad in ["", "--evil", "../x"] {
            #expect(provider.terminalProgram(
                binary: URL(fileURLWithPath: "/bin/claude"), conversationID: bad, config: config, settings: nil, projectPath: "/p", workspace: URL(fileURLWithPath: "/p"), accountOverlay: [:], mcp: nil
            ) == nil)
        }
    }

    // MARK: History

    private static func history(_ workspace: URL, _ environment: [String: String]) throws -> HistoryContext {
        HistoryContext(workspace: workspace, environment: environment, config: ResolvedConfig(PercolatorConfig()), registry: ProcessGroupRegistry(), binary: nil)
    }

    @Test func conversationsAreFoundLikeClaudeTranscripts() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let environment = ["CLAUDE_CONFIG_DIR": temp.url.path]
        let workspace = temp.url.appending(path: "work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let elsewhere = temp.url.appending(path: "projects/-somewhere-else", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data().write(to: elsewhere.appending(path: "\(Self.id).jsonl"))
        let context = try Self.history(workspace, environment)
        for search in [false, true] {
            for id in [Self.id, "00000000-0000-4000-8000-000000000002", "../../etc/passwd", ""] {
                #expect(await provider.hasConversation(id, context: context, searchAllFolders: search)
                    == (ClaudeTranscripts.find(sessionID: id, workspace: workspace, environment: environment, searchAllFolders: search) != nil))
            }
        }
        #expect(await provider.hasConversation(Self.id, context: context, searchAllFolders: true))
        #expect(await !provider.hasConversation(Self.id, context: context, searchAllFolders: false))
    }

    /// #749: a session restored into another folder gets its transcript (and its sidecar folder) copied to that folder's
    /// project directory, so `--resume` finds it there; one already there is never overwritten.
    @Test func relocatingCopiesTheTranscriptIntoTheNewWorkspacesFolder() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let environment = ["CLAUDE_CONFIG_DIR": temp.url.path]
        let old = temp.url.appending(path: "wt-01", directoryHint: .isDirectory)
        let new = temp.url.appending(path: "wt-02", directoryHint: .isDirectory)
        for folder in [old, new] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let projects = temp.url.appending(path: "projects", directoryHint: .isDirectory)
        let source = projects.appending(path: ClaudeTranscripts.folderName(forWorkspace: old), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source.appending(path: "\(Self.id)/subagents"), withIntermediateDirectories: true)
        try Data("line\n".utf8).write(to: source.appending(path: "\(Self.id).jsonl"))
        try Data("sub\n".utf8).write(to: source.appending(path: "\(Self.id)/subagents/a.jsonl"))
        let context = try Self.history(new, environment)

        await provider.relocateConversation(Self.id, context: context)
        let target = projects.appending(path: ClaudeTranscripts.folderName(forWorkspace: new), directoryHint: .isDirectory)
        #expect(try String(contentsOf: target.appending(path: "\(Self.id).jsonl"), encoding: .utf8) == "line\n")
        #expect(try String(contentsOf: target.appending(path: "\(Self.id)/subagents/a.jsonl"), encoding: .utf8) == "sub\n")
        #expect(FileManager.default.fileExists(atPath: source.appending(path: "\(Self.id).jsonl").path), "copied, not moved")

        try Data("newer\n".utf8).write(to: target.appending(path: "\(Self.id).jsonl"))
        await provider.relocateConversation(Self.id, context: context)
        #expect(try String(contentsOf: target.appending(path: "\(Self.id).jsonl"), encoding: .utf8) == "newer\n")
        // An invalid id or one with no transcript anywhere writes nothing.
        await provider.relocateConversation("../../etc/passwd", context: context)
        await provider.relocateConversation("00000000-0000-4000-8000-000000000002", context: context)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).sorted() == [Self.id, "\(Self.id).jsonl"])

        // A folder that can't be written: nothing copied, nothing thrown.
        let third = temp.url.appending(path: "wt-03", directoryHint: .isDirectory)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: projects.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: projects.path) }
        await provider.relocateConversation(Self.id, context: try Self.history(third, environment))
        #expect(!FileManager.default.fileExists(atPath: projects.appending(path: ClaudeTranscripts.folderName(forWorkspace: third)).path))
    }

    @Test func createdConversationsAreClaudeTranscriptsCreated() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let environment = ["CLAUDE_CONFIG_DIR": temp.url.path]
        let workspace = temp.url.appending(path: "work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let since = Date().addingTimeInterval(-60)
        let own = temp.url.appending(path: "projects/\(ClaudeTranscripts.folderName(forWorkspace: workspace))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        let second = "00000000-0000-4000-8000-000000000002"
        for name in [Self.id, second, "not-a-uuid"] { try Data().write(to: own.appending(path: "\(name).jsonl")) }
        let context = try Self.history(workspace, environment)
        for excluding in [Set<String>(), [Self.id]] {
            let viaProvider = await provider.conversationsCreated(since: since, excluding: excluding, context: context)
            #expect(viaProvider.sorted() == ClaudeTranscripts.created(in: workspace, environment: environment, since: since, excluding: excluding).sorted())
        }
        #expect(await provider.conversationsCreated(since: since, excluding: [Self.id], context: context) == [second])
        #expect(await provider.conversationsCreated(since: Date().addingTimeInterval(60), excluding: [], context: context).isEmpty)
    }

    @Test func theHistoryIsClaudeAdapterInTranscriptModeOverTheTranscriptsTail() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let environment = ["CLAUDE_CONFIG_DIR": temp.url.path]
        let workspace = temp.url.appending(path: "work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let context = try Self.history(workspace, environment)
        let url = temp.url.appending(path: "projects/\(ClaudeTranscripts.folderName(forWorkspace: workspace))/\(Self.id).jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(await provider.rebuildHistory(conversationID: Self.id, context: context, byteBudget: 1024) == nil)
        for name in ["transcript-interrupt-then-deny", "text-turn", "thinking-and-tool"] {
            let lines = try ClaudeFixtures.lines(name)
            try Data(lines.map { $0 + Data("\n".utf8) }.joined()).write(to: url)
            let history = try #require(await provider.rebuildHistory(conversationID: Self.id, context: context, byteBudget: 64 * 1024 * 1024))
            var adapter = ClaudeAdapter(mode: .transcript)
            #expect(history.records.count == lines.count)
            for (line, record) in zip(lines, history.records) {
                let direct = adapter.decodeTranscriptLine(line)
                let events = direct.outputs.compactMap { output -> AgentEvent? in
                    if case let .event(event) = output { return event }
                    return nil
                }
                #expect(record.events == events)
                #expect(record.timestamp == direct.timestamp)
            }
            #expect(history.info == adapter.transcriptSessionInfo)
            #expect(history.contextUsage == adapter.transcriptContextUsage)
            #expect(!history.hasTurnResults)
            #expect(history.records.contains { !$0.events.isEmpty }, "\(name)")
            // The budget cuts from the start, at a line boundary.
            let last = try #require(lines.last)
            let cut = try #require(await provider.rebuildHistory(conversationID: Self.id, context: context, byteBudget: last.count + 1))
            #expect(cut.records.count == 1)
        }
    }

    // MARK: Catalog probe

    @Test func theProbeConfigurationIsCatalogProbes() throws {
        let config = try config(#"{"env": {"A": "config"}}"#)
        let base = ["PATH": "/bin", "CLAUDECODE": "1"]
        let overlay = [AccountEnvironment.configVariable: "/accounts/work/config"]
        let home = URL(fileURLWithPath: "/home/daemon")
        #expect(provider.probeConfiguration(binary: URL(fileURLWithPath: "/bin/claude"), config: config, baseEnvironment: base, accountOverlay: overlay, home: home)
            == CatalogProbe.configuration(binary: URL(fileURLWithPath: "/bin/claude"), config: config, baseEnvironment: base, accountOverlay: overlay, home: home))
    }

    @Test(.timeLimit(.minutes(1)))
    func aProbeRunsCatalogProbe() async throws {
        let r = try CatalogProbeTests.Rig()
        defer { r.temp.remove() }
        try r.fake.enqueue(["#control " + FakeLine.initializeResponse(models: [CatalogProbeTests.opus], mode: "default", plan: "Claude Pro", commands: ["compact"], details: [.init(name: "compact", description: "Compact")]), "#control " + CatalogProbeTests.usageAnswer])
        let result = await provider.probe(r.configuration, timeout: .seconds(10), registry: r.registry)
        #expect(result == CatalogProbeResult(
            models: [CatalogProbeTests.opus], plan: "Claude Pro", commands: ["compact"], commandDetails: [.init(name: "compact", description: "Compact")],
            usage: ClaudeAdapter.usage(fromGetUsage: try CatalogProbeTests.payload(CatalogProbeTests.usageAnswer)),
            cliDefaults: AgentSettings(permissionMode: "default")
        ))
        #expect(r.fake.stdinLines() == [CatalogProbeTests.initializeLine, CatalogProbeTests.usageLine, CatalogProbeTests.settingsLine])
        #expect(r.registry.live.isEmpty)
        let missing = ProcessConfiguration(
            executable: r.temp.url.appending(path: "missing"), arguments: [], environment: [:], currentDirectory: r.temp.url
        )
        #expect(await provider.probe(missing, timeout: .seconds(1), registry: r.registry) == nil)
    }

    // MARK: Accounts

    @Test func theAccountOverlayIsAccountEnvironments() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let store = AccountStore(
            root: temp.url.appending(path: "accounts"), sharedClaudeDirectory: temp.url.appending(path: "claude"),
            sharedClaudeJSON: temp.url.appending(path: "claude.json"), sharedCodexDirectory: temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
        )
        try await store.load()
        let account = try await store.create(label: "Work")
        #expect(try await provider.accountOverlay(for: nil, store: store) == [:])
        #expect(try await provider.accountOverlay(for: Account.defaultID, store: store) == [:])
        let overlay = try await provider.accountOverlay(for: account.id, store: store)
        #expect(overlay == (try await AccountEnvironment.overlay(for: account.id, store: store)))
        #expect(overlay.keys.sorted() == [AccountEnvironment.credentialVariable, AccountEnvironment.configVariable].sorted())
        let error = await #expect(throws: ProtocolError.self) { try await provider.accountOverlay(for: "gone", store: store) }
        #expect(error?.code == .accountUnavailable)
    }

    @Test func inheritedAccountVariablesAreClearedLikeAccountEnvironment() {
        let root = URL(fileURLWithPath: "/home/accounts")
        let environment = [
            AccountEnvironment.configVariable: "/home/accounts/claude/x/config", AccountEnvironment.credentialVariable: "/elsewhere", "PATH": "/bin",
        ]
        #expect(provider.clearingInheritedAccount(environment, accountsRoot: root)
            == AccountEnvironment.clearingInherited(environment, accountsRoot: root))
        #expect(provider.clearingInheritedAccount(environment, accountsRoot: root)[AccountEnvironment.configVariable] == nil)
    }

    @Test func authStatusArgumentsPrintJSON() {
        #expect(provider.authStatusArguments == ["auth", "status", "--json"])
    }

    @Test func identityIsAccountIdentityReaders() throws {
        let statuses = [
            #"{"loggedIn":true,"email":"a@b.c","orgName":"Org","subscriptionType":"max"}"#, #"{"loggedIn":false}"#, "not json", #"{"loggedIn":"yes"}"#,
        ]
        for status in statuses {
            #expect(provider.authStatus(Data(status.utf8)) == AccountIdentityReader.authStatus(Data(status.utf8)))
        }
        let temp = try TempDir()
        defer { temp.remove() }
        #expect(provider.identity(fromConfigDirectory: temp.url) == nil)
        try #"{"oauthAccount":{"emailAddress":"a@b.c","organizationType":"claude_max"}}"#
            .write(to: temp.url.appending(path: ".claude.json"), atomically: true, encoding: .utf8)
        let identity = provider.identity(fromConfigDirectory: temp.url)
        #expect(identity == AccountIdentityReader.fromConfigFile(temp.url))
        #expect(identity?.subscriptionType == "max")
    }

    @Test func itMakesAClaudeConnection() {
        #expect(provider.makeConnection() is ClaudeConnection)
    }
}
