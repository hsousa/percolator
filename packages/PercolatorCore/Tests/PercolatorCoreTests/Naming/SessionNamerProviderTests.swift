import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Naming end to end on the session's own provider (#305): `SessionManager` + `SessionNamer` + the daemon's routing
/// (`NameGeneratorRouter` over `OnDeviceNameGenerator` and `ProviderNameGenerator`) with the default models
/// (`["apple","cheapest"]`), against `FakeCodex` replaying the recorded `name` run and a fake `claude` (no tokens). The
/// host has no `claude` unless a test gives it one; the agents' Codex and the one-shot's are separate fakes.
@Suite(.timeLimit(.minutes(1))) struct SessionNamerProviderTests {
    static let codexName = GeneratedName(title: "Fix Keychain Launch Crash", branch: "fix-keychain-launch-crash")

    struct Rig {
        let f: ManagerFixture
        /// The `codex` the sessions' agents run (global config).
        let agentCodex: FakeCodex
        /// The `codex` the naming one-shot runs.
        let namingCodex: FakeCodex
        /// The `claude` the naming one-shot runs (only on a host with `claude`).
        let namingClaude: FakeClaude
        let onDevice: FakeOnDeviceModel
        /// The one-shot's process groups.
        let registry = ProcessGroupRegistry()
        let namer: SessionNamer
        let project: Project

        init(
            onDevice: FakeOnDeviceModel = FakeOnDeviceModel(available: false, .fail), claudeOnHost: Bool = false,
            defaultProvider: ProviderID? = .codex
        ) async throws {
            var codex = CodexProvider.patient
            codex.mirrorMinimumInterval = .zero
            let providers = AgentProviders([ClaudeProvider(), codex])
            f = try await ManagerFixture.make(providers: providers)
            agentCodex = try FakeCodex.make(in: f.temp.url)
            namingCodex = try FakeCodex.make(in: f.temp.url)
            namingClaude = try FakeClaude.make(in: f.temp.url.appending(path: "naming", directoryHint: .isDirectory))
            self.onDevice = onDevice
            // Agents: Codex always, `claude` only when the host has it (no `claude` on the fixture's PATH).
            let agentClaude = claudeOnHost ? #""claude": {"binaryPath": "\#(f.fake.executable.path)"},"# : ""
            let global = #"""
            {\#(agentClaude)
             "codex": {"binaryPath": "\#(agentCodex.executable.path)"},
             "env": {"FAKE_CLAUDE_DIR": "\#(f.fake.directory.path)", "CLAUDE_CONFIG_DIR": "\#(f.claudeHome.path)",
                     "FAKE_CODEX_DIR": "\#(agentCodex.directory.path)"}}
            """#
            try global.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
            let namingClaudePath = claudeOnHost ? #""claude": {"binaryPath": "\#(namingClaude.executable.path)"},"# : ""
            let config = ResolvedConfig(try JSONDecoder().decode(
                PercolatorConfig.self, from: Data(#"{\#(namingClaudePath) "codex": {"binaryPath": "\#(namingCodex.executable.path)"}}"#.utf8)
            ))
            let environment = namingCodex.environment.merging(namingClaude.environment) { _, new in new }
                .merging(["PATH": "/usr/bin:/bin", "HOME": f.temp.url.path]) { _, new in new }
            let store = f.store
            let generator = ProviderNameGenerator(
                accounts: f.accounts, providers: providers, catalog: { id in await store.modelCatalogs[id] ?? [] },
                config: { config }, environment: { environment }, home: f.paths.root, timeout: TestTiming.beyondTheTimeLimit, registry: registry
            )
            namer = SessionNamer(
                manager: f.manager, generator: NameGeneratorRouter(onDevice: OnDeviceNameGenerator(model: onDevice), fallback: generator),
                resolver: StubResolver(title: nil)
            )
            await f.manager.setNamer(namer)
            let added = try await f.manager.addProject(path: f.repo.path)
            project = try await f.store.updateProject(added.id) { $0.defaultProvider = defaultProvider }
        }

        /// A worktree session of the project's default provider named `placeholder`, waiting for its name (no prompt, so
        /// no agent runs).
        func pendingSession(accountID: AccountID? = nil) async throws -> Session {
            let session = try await f.manager.createSession(SessionCreateParams(
                projectID: project.id, name: "placeholder", workspace: .newWorktree(branch: nil, baseRef: nil), accountID: accountID
            )).session
            return try await f.store.updateSession(session.id) { $0.namePending = true }
        }

        func name(_ session: Session, prompt: String = CodexNameOneShotTests.task) async {
            await namer.start(session: session.id, prompt: prompt, match: nil, renameBranch: true)
            await namer.waitForIdle()
        }

        func stored(_ id: SessionID) async throws -> Session {
            try #require(await f.store.session(id))
        }

        static func branch(of session: Session) -> String? {
            guard case let .worktree(_, branch, _, _) = session.workspace else { return nil }
            return branch
        }

        func expectPlaceholder(_ id: SessionID) async throws {
            let stored = try await stored(id)
            #expect(stored.name == "placeholder" && Self.branch(of: stored) == "placeholder")
            #expect(stored.namePending == nil)
        }
    }

    /// No `claude` anywhere: a prompt-first session of a Codex project is named (title and branch) by a Codex one-shot,
    /// the unavailable on-device model (`apple`, first in the default list) falling through to the provider's cheapest.
    @Test(.timeLimit(.minutes(1)))
    func aCodexOnlyHostNamesAPromptFirstCodexSession() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let empty = ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data("{}".utf8)))
        #expect(ClaudeProvider().resolveBinary(config: empty, environment: ["PATH": "/usr/bin:/bin"]) == nil, "a Codex-only host")
        try r.agentCodex.enqueue(fixture: "turn")
        try r.namingCodex.enqueue(try CodexNameOneShotTests.recorded())

        let created = try await r.f.manager.createSession(SessionCreateParams(
            projectID: r.project.id, name: "", workspace: nil, prompt: CodexNameOneShotTests.task
        ))
        #expect(created.promptError == nil)
        #expect(created.session.agents[0].provider == .codex)
        #expect(created.session.namePending == true)
        await r.namer.waitForIdle()

        let stored = try await r.stored(created.session.id)
        #expect(stored.name == Self.codexName.title)
        #expect(Rig.branch(of: stored) == Self.codexName.branch)
        #expect(try await WorktreeService().branchExists(repository: r.f.repo, branch: Self.codexName.branch))
        #expect(stored.namePending == nil)
        #expect(r.onDevice.calls.isEmpty, "unavailable: never asked")
        #expect(r.namingCodex.launches() == [["app-server", "--listen", "stdio://"]])
        let thread = try #require(r.namingCodex.stdinMessages().first { $0["method"]?.stringValue == "thread/start" }?["params"])
        #expect(thread["model"] == .string("gpt-6-luna"))
        #expect(r.namingClaude.launches().isEmpty && r.f.fake.launches().isEmpty, "no claude runs")
        await ProviderNameGeneratorTests.expectGone(try #require(r.namingCodex.launchPIDs().first))
        #expect(r.registry.live.isEmpty)
        await r.f.agents.stop(created.session.agents.map(\.id))
    }

    /// A limit in force: only `apple` runs (named when it answers, placeholder when unavailable); Codex never starts.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aLimitedCodexSessionOnlyTriesTheOnDeviceModel(_ available: Bool) async throws {
        let answer = OnDeviceNameAnswer(title: "Fix Keychain Crash", branch: "fix-keychain-crash")
        let r = try await Rig(onDevice: FakeOnDeviceModel(available: available, .answer(answer)))
        defer { r.f.temp.remove() }
        try r.namingCodex.enqueue(try CodexNameOneShotTests.recorded())
        let session = try await r.pendingSession()
        #expect(session.agents[0].provider == .codex)
        _ = try await r.f.store.updateSession(session.id) { session in
            session.agents[0].limit = AgentLimit(kind: .session, resetsAt: Date().addingTimeInterval(3600))
        }
        await r.name(session)
        #expect(r.onDevice.calls.count == (available ? 1 : 0))
        #expect(r.namingCodex.launchPIDs().isEmpty)
        if available {
            let stored = try await r.stored(session.id)
            #expect(stored.name == "Fix Keychain Crash" && Rig.branch(of: stored) == "fix-keychain-crash")
        } else {
            try await r.expectPlaceholder(session.id)
        }
    }

    /// A pinned Codex account that needs a new sign-in: nothing runs, the placeholder stays.
    @Test(.timeLimit(.minutes(1)))
    func aCodexAccountNeedingReauthKeepsThePlaceholder() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        try r.namingCodex.enqueue(try CodexNameOneShotTests.recorded())
        let account = try await r.f.accounts.create(label: "Codex work", provider: .codex)
        let session = try await r.pendingSession(accountID: account.id)
        #expect(session.accountID == account.id)
        _ = try await r.f.accounts.update(account.id) { $0.needsReauth = true }
        await r.name(session)
        #expect(r.namingCodex.launchPIDs().isEmpty)
        try await r.expectPlaceholder(session.id)
    }

    /// Codex signed out under the session's account (the recorded auth failure ends the naming turn): placeholder kept,
    /// the app-server gone.
    @Test(.timeLimit(.minutes(1)))
    func aSignedOutCodexTurnKeepsThePlaceholder() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        let failure = try FakeCodex.scenario("auth-failure")
        let completed = try #require(failure.last { $0.contains(#""method":"turn/completed""#) })
        let error = try #require(failure.last { $0.contains(#""method":"error""#) })
        try r.namingCodex.enqueue(try CodexNameOneShotTests.recorded(through: #""method":"turn/started""#) + [error, completed])
        let account = try await r.f.accounts.create(label: "Codex work", provider: .codex)
        let session = try await r.pendingSession(accountID: account.id)
        await r.name(session)
        #expect(r.namingCodex.launchPIDs().count == 1)
        try await r.expectPlaceholder(session.id)
        await ProviderNameGeneratorTests.expectGone(try #require(r.namingCodex.launchPIDs().first))
        #expect(r.registry.live.isEmpty)
    }

    /// The person renames the session while the Codex one-shot is in its turn: the one-shot is cancelled (its app-server
    /// gone) and the person's name stays.
    @Test(.timeLimit(.minutes(1)))
    func aManualRenameMidFlightCancelsTheCodexOneShot() async throws {
        let r = try await Rig()
        defer { r.f.temp.remove() }
        try r.namingCodex.enqueue(try CodexNameOneShotTests.recorded(through: "@ID:turn/start@") + ["#hang"])
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: CodexNameOneShotTests.task, match: nil, renameBranch: true)
        #expect(try await r.namingCodex.waitForStdinLine(containing: "turn/start") != nil)
        let pid = try #require(r.namingCodex.launchPIDs().first)
        let start = ContinuousClock.now
        _ = try await r.f.manager.renameSession(SessionRenameParams(sessionID: session.id, name: "Mine"))
        await r.namer.waitForIdle()
        #expect(ContinuousClock.now - start < TestTiming.prompt, "well before the one-shot's timeout")
        await ProviderNameGeneratorTests.expectGone(pid)
        #expect(r.registry.live.isEmpty)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Mine" && Rig.branch(of: stored) == "placeholder")
        #expect(stored.namePending == nil)
    }

    /// A Claude session on the same daemon still names with `claude -p --model haiku` (`cheapest`), never Codex.
    @Test(.timeLimit(.minutes(1)))
    func aClaudeSessionStillNamesWithClaudeHaiku() async throws {
        let r = try await Rig(claudeOnHost: true, defaultProvider: nil)
        defer { r.f.temp.remove() }
        try r.namingClaude.enqueue([ProviderNameGeneratorTests.answer])
        let session = try await r.pendingSession()
        #expect(session.agents[0].provider == .claude)
        await r.name(session, prompt: "fix it")
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix It" && Rig.branch(of: stored) == "fix-it")
        let argv = try #require(r.namingClaude.launches().first)
        #expect(argv.first == "-p")
        let model = try #require(argv.firstIndex(of: "--model"))
        #expect(argv[model + 1] == "haiku")
        #expect(r.namingCodex.launchPIDs().isEmpty)
        await ProviderNameGeneratorTests.expectGone(try #require(r.namingClaude.launchPIDs().first))
    }
}
