import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The provider-neutral name generator, against a shell script standing in for `claude` (no tokens): which models, accounts
/// and binaries it refuses before launching, and the account overlay a launch gets. The process itself: `ClaudeNameOneShotTests`.
@Suite(.timeLimit(.minutes(1))) struct ProviderNameGeneratorTests {
    static let answer = #"{"type":"result","is_error":false,"result":"{\"title\":\"Fix It\",\"branch\":\"fix-it\"}"}"#

    struct Rig {
        let temp: TempDir
        let home: URL
        let claude: URL
        let accounts: AccountStore
        let registry = ProcessGroupRegistry()

        init() async throws {
            temp = try TempDir()
            home = temp.url.appending(path: "home", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            claude = temp.url.appending(path: "claude")
            let shared = temp.url.appending(path: "claude-home", directoryHint: .isDirectory)
            accounts = AccountStore(
                root: temp.url.appending(path: "accounts", directoryHint: .isDirectory),
                database: try testDatabase(in: temp.url), sharedClaudeDirectory: shared, sharedClaudeJSON: temp.url.appending(path: "claude.json"), sharedCodexDirectory: temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
            )
            await accounts.load()
        }

        func file(_ name: String) -> URL { temp.url.appending(path: name) }

        /// The fake `claude`: records its pid, argv (NUL-separated), cwd, account variable and stdin, then runs `body`.
        func install(_ body: String) throws {
            let script = """
            #!/bin/sh
            echo $$ > "${0%/*}/pid"
            printf '%s\\0' "$@" > "${0%/*}/argv"
            pwd > "${0%/*}/cwd"
            printf '%s' "${CLAUDE_CONFIG_DIR:-none}" > "${0%/*}/config-dir"
            cat > "${0%/*}/stdin"
            \(body)
            """
            try FakeExecutable.install(script, at: claude)
        }

        /// `claude` plus a second registered provider (Claude under the id `second`, which has no naming).
        func providers() -> AgentProviders {
            AgentProviders([ClaudeProvider(), TestAliasProvider(Self.second, loginScratch: temp.url)])
        }

        static let second = ProviderID(rawValue: "second")

        func oneShot(timeout: Duration = .seconds(30), binaryPath: String? = nil, providers: AgentProviders = .default) -> ProviderNameGenerator {
            // swiftlint:disable:next force_try
            let decoded = try! JSONDecoder().decode(
                PercolatorConfig.self, from: Data(#"{"claude": {"binaryPath": "\#(binaryPath ?? claude.path)"}}"#.utf8)
            )
            let config = ResolvedConfig(decoded)
            let homePath = temp.url.path
            return ProviderNameGenerator(
                accounts: accounts, providers: providers, catalog: { _ in [] }, config: { config }, environment: { ["PATH": "/usr/bin:/bin", "HOME": homePath] },
                home: home, timeout: timeout, registry: registry
            )
        }

        func generate(
            _ shot: ProviderNameGenerator, account: AccountID? = nil, model: String = "haiku", provider: ProviderID = .claude
        ) async -> GeneratedName? {
            await shot.generate(task: "fix the flaky sync", instructions: "Prefer short words.", model: model, provider: provider, account: account)
        }

        var launched: Bool { FileManager.default.fileExists(atPath: file("pid").path) }

        func pid() throws -> pid_t {
            let text = try String(contentsOf: file("pid"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            return try #require(pid_t(text))
        }

        func argv() throws -> [String] {
            var parts = try String(contentsOf: file("argv"), encoding: .utf8).components(separatedBy: "\0")
            if parts.last == "" { parts.removeLast() }
            return parts
        }

        func read(_ name: String) throws -> String {
            try String(contentsOf: file(name), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Waits until `pid` no longer exists (the test's time limit bounds it): a SIGTERMed grandchild is reaped by launchd, not by us.
    static func expectGone(_ pid: pid_t) async {
        _ = await waitFor { kill(pid, 0) != 0 }
        #expect(kill(pid, 0) == -1 && errno == ESRCH, "pid \(pid) still exists")
    }

    @Test(.timeLimit(.minutes(1)))
    func aGoodAnswerIsTheNormalizedNameAndTheArgvIsTheSpecs() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        #expect(await r.generate(r.oneShot()) == GeneratedName(title: "Fix It", branch: "fix-it"))
        #expect(try r.argv() == [
            "-p", "--model", "haiku", "--output-format", "json", "--tools", "", "--setting-sources", "", "--disable-slash-commands",
            "--no-session-persistence", "--strict-mcp-config",
            "--system-prompt", NamingPrompt.system, NamingPrompt.user(task: "fix the flaky sync", instructions: "Prefer short words.")
        ])
        #expect(try r.read("cwd") == r.home.path)
        #expect(try r.read("stdin").isEmpty, "stdin is closed at once")
        let systemConfig = try await r.accounts.ensureSystemHome(.claude).path
        #expect(try r.read("config-dir") == systemConfig, "the System account's Percolator-owned home (ADR 0054)")
        await Self.expectGone(try r.pid())
        #expect(r.registry.live.isEmpty)
    }

    /// #1014: the outcome judge launches like naming, on the provider's cheapest model; a provider without a judge is nil.
    @Test(.timeLimit(.minutes(1)))
    func theOutcomeJudgeRunsOnTheCheapestModelAndOnlyWhereTheProviderJudges() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install(#"echo '{"is_error":false,"result":"DONE"}'"#)
        let judge = ProviderTurnOutcomeJudge(launcher: r.oneShot(providers: r.providers()))
        #expect(await judge.isFinished(finalMessage: "Merged.", provider: .claude, account: nil) == true)
        let argv = try r.argv()
        let model = try #require(argv.firstIndex(of: "--model"))
        #expect(argv[model + 1] == "haiku")
        #expect(argv.last == TurnOutcomePrompt.user(finalMessage: "Merged."))
        await Self.expectGone(try r.pid())
        try FileManager.default.removeItem(at: r.file("pid"))
        #expect(await judge.isFinished(finalMessage: "Merged.", provider: Rig.second, account: nil) == nil)
        #expect(!r.launched, "the second provider has no judge")
        // A provider that doesn't compact (Codex) has no judge of its own: the default answers nil without launching.
        let request = NameRequest(binary: r.claude, environment: [:], directory: r.home, task: "Merged.", instructions: nil, model: "m")
        #expect(await CodexProvider().judgeFinished(request, timeout: .seconds(30), registry: r.registry) == nil)
        #expect(!r.launched)
    }

    @Test(.timeLimit(.minutes(1)))
    func theConfiguredModelIsPassed() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        _ = await r.oneShot().generate(task: "t", instructions: nil, model: "claude-sonnet-5", provider: .claude, account: nil)
        let argv = try r.argv()
        let model = try #require(argv.firstIndex(of: "--model"))
        #expect(argv[model + 1] == "claude-sonnet-5")
        #expect(argv.last == NamingPrompt.user(task: "t", instructions: nil))
    }

    /// `sessions.autoName.model` may come from a repo's config: one that would read as a flag (or is empty) never launches.
    @Test func aModelThatLooksLikeAFlagNeverLaunches() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        for model in ["--settings=/tmp/evil.json", "-x", "", "  "] {
            #expect(await r.oneShot().generate(task: "t", instructions: nil, model: model, provider: .claude, account: nil) == nil)
        }
        #expect(!r.launched)
    }

    /// `apple` is the on-device model's token: never passed to `claude` as `--model`.
    @Test func theOnDeviceTokenNeverLaunches() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        for model in ["apple", "Apple", " APPLE "] {
            #expect(await r.oneShot().generate(task: "t", instructions: nil, model: model, provider: .claude, account: nil) == nil)
        }
        #expect(!r.launched)
    }

    @Test(.timeLimit(.minutes(1)))
    func aStoredAccountRunsUnderItsOverlay() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        let account = try await r.accounts.create(label: "Work")
        try r.install("echo '\(Self.answer)'")
        #expect(await r.generate(r.oneShot(), account: account.id) == GeneratedName(title: "Fix It", branch: "fix-it"))
        let expected = try await r.accounts.ensureConfigDir(account.id).path
        #expect(try r.read("config-dir") == expected)
    }

    @Test(.timeLimit(.minutes(1)))
    func anAccountNeedingReauthOrGoneNeverLaunches() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        let account = try await r.accounts.create(label: "Work")
        _ = try await r.accounts.update(account.id) { $0.needsReauth = true }
        try r.install("echo '\(Self.answer)'")
        #expect(await r.generate(r.oneShot(), account: account.id) == nil)
        #expect(await r.generate(r.oneShot(), account: "removed") == nil)
        #expect(!r.launched)
    }

    /// A Codex account's directory is its `CODEX_HOME`: Claude never runs under it, and naming never prepares it.
    @Test(.timeLimit(.minutes(1)))
    func anotherProvidersAccountNeverLaunchesNorTouchesItsDirectory() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        let codex = try await r.accounts.create(label: "Codex work", provider: .codex)
        let directory = await r.accounts.credentialDirectory(codex.id)
        try FileManager.default.removeItem(at: directory)
        try r.install("echo '\(Self.answer)'")
        #expect(await r.generate(r.oneShot(), account: codex.id) == nil)
        #expect(await r.generate(r.oneShot(), account: Account.systemID(for: .codex)) == nil)
        #expect(!r.launched)
        #expect(!FileManager.default.fileExists(atPath: directory.path), "not recreated")
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "config").path))
        // Claude's naming is unchanged beside it.
        let claude = try await r.accounts.create(label: "Work")
        #expect(await r.generate(r.oneShot(), account: claude.id) == GeneratedName(title: "Fix It", branch: "fix-it"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingBinaryIsNil() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        #expect(await r.generate(r.oneShot(binaryPath: r.file("no-claude").path)) == nil)
        #expect(r.registry.live.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func cheapestIsTheProvidersNamingModel() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        for token in ["cheapest", " Cheapest "] {
            try? FileManager.default.removeItem(at: r.file("argv"))
            #expect(await r.generate(r.oneShot(), model: token) == GeneratedName(title: "Fix It", branch: "fix-it"), "\(token)")
            let argv = try r.argv()
            let model = try #require(argv.firstIndex(of: "--model"))
            #expect(argv[model + 1] == "haiku")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aLiteralModelPassesThroughUnchanged() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        _ = await r.generate(r.oneShot(), model: "sonnet")
        let argv = try r.argv()
        #expect(argv[try #require(argv.firstIndex(of: "--model")) + 1] == "sonnet")
    }

    /// A provider without a naming model: `cheapest` has nothing to resolve to, so nothing launches.
    @Test(.timeLimit(.minutes(1)))
    func cheapestWithoutANamingModelIsNilAndLaunchesNothing() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        #expect(await r.generate(r.oneShot(providers: r.providers()), model: "cheapest", provider: Rig.second) == nil)
        #expect(!r.launched)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnregisteredProviderIsNilAndLaunchesNothing() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        #expect(await r.generate(r.oneShot(), model: "haiku", provider: ProviderID(rawValue: "nowhere")) == nil)
        #expect(await r.generate(r.oneShot(), model: "cheapest", provider: ProviderID(rawValue: "nowhere")) == nil)
        #expect(!r.launched)
    }

    /// The account must be the request's provider's, whichever provider that is.
    @Test(.timeLimit(.minutes(1)))
    func anAccountOfAnotherProviderThanTheRequestsNeverLaunches() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        let claude = try await r.accounts.create(label: "Work")
        #expect(await r.generate(r.oneShot(providers: r.providers()), account: claude.id, model: "haiku", provider: Rig.second) == nil)
        #expect(!r.launched)
    }
}

/// Codex sessions: the generator hands the Codex provider a request under a Codex account's `CODEX_HOME`, never another
/// provider's account nor one needing a new sign-in (`FakeCodex` replays the recorded `name` run).
extension ProviderNameGeneratorTests {
    static func codexShot(_ r: Rig, fake: FakeCodex, catalog: [ModelInfo] = []) -> ProviderNameGenerator {
        // swiftlint:disable:next force_try
        let decoded = try! JSONDecoder().decode(
            PercolatorConfig.self, from: Data(#"{"codex": {"binaryPath": "\#(fake.executable.path)"}}"#.utf8)
        )
        let config = ResolvedConfig(decoded)
        let base = fake.environment.merging(["PATH": "/usr/bin:/bin", "HOME": r.temp.url.path]) { _, new in new }
        return ProviderNameGenerator(
            accounts: r.accounts, catalog: { _ in catalog }, config: { config }, environment: { base }, home: r.home,
            timeout: .seconds(30), registry: r.registry
        )
    }

    static func generateCodex(_ shot: ProviderNameGenerator, account: AccountID?, model: String = "cheapest") async -> GeneratedName? {
        await shot.generate(task: CodexNameOneShotTests.task, instructions: nil, model: model, provider: .codex, account: account)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCodexAccountOnACodexSessionRunsUnderItsCodexHomeWithTheCheapestModel() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        let fake = try FakeCodex.make(in: r.temp.url)
        try fake.enqueue(try CodexNameOneShotTests.recorded())
        let account = try await r.accounts.create(label: "Codex work", provider: .codex)
        var catalog = try CodexNameOneShotTests.catalog()
        catalog.append(ModelInfo(value: "gpt-9-luna", displayName: "Luna"))
        let name = await Self.generateCodex(Self.codexShot(r, fake: fake, catalog: catalog), account: account.id)
        #expect(name == GeneratedName(title: "Fix Keychain Launch Crash", branch: "fix-keychain-launch-crash"))
        let directory = try await r.accounts.ensureConfigDir(account.id).standardizedFileURL.path
        #expect(fake.launchCodexHomes().map { $0.map { URL(fileURLWithPath: $0).standardizedFileURL.path } } == [directory])
        let thread = try #require(fake.stdinMessages().first { $0["method"]?.stringValue == "thread/start" }?["params"])
        #expect(thread["model"] == .string("gpt-6-luna"))
        #expect(thread["cwd"] == .string(r.home.path))
        await Self.expectGone(try #require(fake.launchPIDs().first))
    }

    @Test(.timeLimit(.minutes(1)))
    func theSystemAccountOnACodexSessionRunsInTheSystemHome() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        let fake = try FakeCodex.make(in: r.temp.url)
        try fake.enqueue(try CodexNameOneShotTests.recorded())
        let name = await Self.generateCodex(Self.codexShot(r, fake: fake), account: nil)
        #expect(name == GeneratedName(title: "Fix Keychain Launch Crash", branch: "fix-keychain-launch-crash"))
        #expect(fake.launchCodexHomes() == [await r.accounts.systemDirectory(.codex).path])
        let thread = try #require(fake.stdinMessages().first { $0["method"]?.stringValue == "thread/start" }?["params"])
        #expect(thread["model"] == .string(CodexProvider.fallbackNamingModel), "an empty catalog gives the fallback")
    }

    @Test(.timeLimit(.minutes(1)))
    func aClaudeAccountOnACodexSessionIsRefused() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        let fake = try FakeCodex.make(in: r.temp.url)
        try fake.enqueue(try CodexNameOneShotTests.recorded())
        let claude = try await r.accounts.create(label: "Work")
        #expect(await Self.generateCodex(Self.codexShot(r, fake: fake), account: claude.id) == nil)
        #expect(fake.launchPIDs().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCodexAccountNeedingReauthNeverLaunches() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        let fake = try FakeCodex.make(in: r.temp.url)
        try fake.enqueue(try CodexNameOneShotTests.recorded())
        let account = try await r.accounts.create(label: "Codex work", provider: .codex)
        _ = try await r.accounts.update(account.id) { $0.needsReauth = true }
        #expect(await Self.generateCodex(Self.codexShot(r, fake: fake), account: account.id) == nil)
        #expect(fake.launchPIDs().isEmpty)
    }
}
