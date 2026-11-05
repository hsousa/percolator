import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The `claude -p` one-shot that names a session, against a shell script standing in for `claude` (no tokens): its argv,
/// environment and working directory, its output parsed or refused, and its process always gone when it returns.
@Suite struct NameOneShotTests {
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
                sharedClaudeDirectory: shared, sharedClaudeJSON: temp.url.appending(path: "claude.json"), sharedCodexDirectory: temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
            )
            try await accounts.load()
        }

        func file(_ name: String) -> URL { temp.url.appending(path: name) }

        /// The fake `claude`: records its pid, argv (NUL-separated), cwd, account variable and stdin, then runs `body`.
        func install(_ body: String) throws {
            let script = """
            #!/bin/sh
            echo $$ > "\(file("pid").path)"
            printf '%s\\0' "$@" > "\(file("argv").path)"
            pwd > "\(file("cwd").path)"
            printf '%s' "${CLAUDE_CONFIG_DIR:-none}" > "\(file("config-dir").path)"
            cat > "\(file("stdin").path)"
            \(body)
            """
            try script.write(to: claude, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        }

        func oneShot(timeout: Duration = .seconds(30), binaryPath: String? = nil) -> NameOneShot {
            // swiftlint:disable:next force_try
            let decoded = try! JSONDecoder().decode(
                PercolatorConfig.self, from: Data(#"{"claude": {"binaryPath": "\#(binaryPath ?? claude.path)"}}"#.utf8)
            )
            let config = ResolvedConfig(decoded)
            let homePath = temp.url.path
            return NameOneShot(
                accounts: accounts, config: { config }, environment: { ["PATH": "/usr/bin:/bin", "HOME": homePath] },
                home: home, timeout: timeout, registry: registry
            )
        }

        func generate(_ shot: NameOneShot, account: AccountID? = nil) async -> GeneratedName? {
            await shot.generate(task: "fix the flaky sync", instructions: "Prefer short words.", model: "haiku", account: account)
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

    /// Waits (bounded) until `pid` no longer exists: a SIGTERMed grandchild is reaped by launchd, not by us.
    static func expectGone(_ pid: pid_t) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while kill(pid, 0) == 0, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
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
        #expect(try r.read("config-dir") == "none", "the default account has no overlay")
        await Self.expectGone(try r.pid())
        #expect(r.registry.live.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func theConfiguredModelIsPassed() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        _ = await r.oneShot().generate(task: "t", instructions: nil, model: "claude-sonnet-5", account: nil)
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
            #expect(await r.oneShot().generate(task: "t", instructions: nil, model: model, account: nil) == nil)
        }
        #expect(!r.launched)
    }

    /// `apple` is the on-device model's token: never passed to `claude` as `--model`.
    @Test func theOnDeviceTokenNeverLaunches() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        for model in ["apple", "Apple", " APPLE "] {
            #expect(await r.oneShot().generate(task: "t", instructions: nil, model: model, account: nil) == nil)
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
    func badAnswersAreNil() async throws {
        let answers = [
            "echo 'not json at all'",
            #"echo '{"is_error":true,"result":"{\"title\":\"Fix It\",\"branch\":\"fix-it\"}"}'"#,
            #"echo '{"is_error":false,"result":"I would call it Fix It"}'"#,
            #"echo '{"is_error":false,"result":"{\"title\":\"  \",\"branch\":\"fix-it\"}"}'"#,
            #"echo '{"is_error":false,"result":"{\"title\":\"Fix It\",\"branch\":\"///\"}"}'"#,
            "exit 0"
        ]
        for body in answers {
            let r = try await Rig()
            defer { r.temp.remove() }
            try r.install(body)
            #expect(await r.generate(r.oneShot()) == nil, "\(body)")
            #expect(r.launched)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aNonZeroExitIsNilEvenWithAGoodAnswer() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'; exit 1")
        #expect(await r.generate(r.oneShot()) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func chatterOnOtherLinesStillFindsTheAnswer() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install("echo 'warning: something'; echo '\(Self.answer)'")
        #expect(await r.generate(r.oneShot()) == GeneratedName(title: "Fix It", branch: "fix-it"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aSlowClaudeTimesOutAndItsWholeGroupIsKilled() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install(#"sleep 60 & echo $! > "\#(r.file("child").path)"; wait"#)
        let started = ContinuousClock.now
        #expect(await r.generate(r.oneShot(timeout: .seconds(1))) == nil)
        #expect(ContinuousClock.now - started < TestTiming.prompt)
        await Self.expectGone(try r.pid())
        await Self.expectGone(try #require(pid_t(try r.read("child"))))
        #expect(r.registry.live.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingKillsTheOneShot() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install(#"sleep 60 & echo $! > "\#(r.file("child").path)"; wait"#)
        let shot = r.oneShot()
        let task = Task { await r.generate(shot) }
        let deadline = ContinuousClock.now + TestTiming.prompt
        while !FileManager.default.fileExists(atPath: r.file("child").path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let started = ContinuousClock.now
        task.cancel()
        #expect(await task.value == nil)
        #expect(ContinuousClock.now - started < TestTiming.prompt)
        await Self.expectGone(try r.pid())
        await Self.expectGone(try #require(pid_t(try r.read("child"))))
        #expect(r.registry.live.isEmpty)
    }

    @Test func alreadyCancelledNeverLaunches() async throws {
        let r = try await Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        let shot = r.oneShot()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await r.generate(shot)
        }
        #expect(await task.value == nil)
        #expect(!r.launched)
    }
}
