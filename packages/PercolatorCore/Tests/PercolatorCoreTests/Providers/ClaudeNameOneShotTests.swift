import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The `claude -p` naming one-shot, driven directly against a shell script standing in for `claude` (no tokens): its argv,
/// working directory and environment, its output parsed or refused, and its process (group) always gone when it returns.
@Suite(.timeLimit(.minutes(1))) struct ClaudeNameOneShotTests {
    static let answer = #"{"type":"result","is_error":false,"result":"{\"title\":\"Fix It\",\"branch\":\"fix-it\"}"}"#

    struct Rig {
        let temp: TempDir
        let home: URL
        let claude: URL
        let registry = ProcessGroupRegistry()

        init() throws {
            temp = try TempDir()
            home = temp.url.appending(path: "home", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            claude = temp.url.appending(path: "claude")
        }

        func file(_ name: String) -> URL { temp.url.appending(path: name) }

        /// The fake `claude`: records its pid, argv (NUL-separated), cwd, `CLAUDE_CONFIG_DIR` and stdin, then runs `body`.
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

        /// A fake that never answers: it backgrounds a `sleep 60` child and publishes its pid as `child` by rename, so
        /// `child` exists only once the pid is complete (`echo > child` creates the file before writing it, #624).
        func installSlowClaude() throws {
            let child = file("child").path
            try install(#"sleep 60 & echo $! > "\#(child).tmp" && mv "\#(child).tmp" "\#(child)"; wait"#)
        }

        func request(binary: URL? = nil, model: String = "haiku", environment: [String: String] = [:]) -> NameRequest {
            var env = ["PATH": "/usr/bin:/bin", "HOME": temp.url.path]
            env.merge(environment) { _, new in new }
            return NameRequest(
                binary: binary ?? claude, environment: env, directory: home, task: "fix the flaky sync",
                instructions: "Prefer short words.", model: model
            )
        }

        /// `clock` times the timeout; the default is frozen, so only the fake's exit (or a cancel) ends a launch.
        func generate(
            _ request: NameRequest? = nil, timeout: Duration = .seconds(30), clock: any Clock<Duration> = ManualClock()
        ) async -> GeneratedName? {
            await ClaudeNameOneShot.generate(request ?? self.request(), timeout: timeout, registry: registry, clock: clock)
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

    @Test(.timeLimit(.minutes(1)))
    func aGoodAnswerIsTheNormalizedNameAndTheArgvIsTheSpecs() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        #expect(await r.generate() == GeneratedName(title: "Fix It", branch: "fix-it"))
        #expect(try r.argv() == [
            "-p", "--model", "haiku", "--output-format", "json", "--tools", "", "--setting-sources", "", "--disable-slash-commands",
            "--no-session-persistence", "--strict-mcp-config",
            "--system-prompt", NamingPrompt.system, NamingPrompt.user(task: "fix the flaky sync", instructions: "Prefer short words.")
        ])
        #expect(try r.read("cwd") == r.home.path)
        #expect(try r.read("stdin").isEmpty, "stdin is closed at once")
        #expect(try r.read("config-dir") == "none")
        await ProviderNameGeneratorTests.expectGone(try r.pid())
        #expect(r.registry.live.isEmpty)
    }

    /// #1014: the same one-shot judges a turn's final message with the outcome prompt.
    @Test(.timeLimit(.minutes(1)))
    func theOutcomeJudgeReadsDoneOrOpenWithItsOwnPrompt() async throws {
        let cases: [(body: String, verdict: Bool?)] = [
            (#"echo '{"is_error":false,"result":"DONE"}'"#, true),
            (#"echo '{"is_error":false,"result":"open."}'"#, false),
            (#"echo '{"is_error":true,"result":"DONE"}'"#, nil),
            (#"echo '{"is_error":false,"result":"It is done, I think"}'"#, nil),
            ("echo 'not json'", nil),
        ]
        for (body, verdict) in cases {
            let r = try Rig()
            defer { r.temp.remove() }
            try r.install(body)
            var request = r.request()
            request.task = "Merged and closed."
            #expect(await ClaudeNameOneShot.judgeFinished(request, timeout: .seconds(30), registry: r.registry, clock: ManualClock()) == verdict, "\(body)")
            let argv = try r.argv()
            #expect(argv.suffix(3) == ["--system-prompt", TurnOutcomePrompt.system, TurnOutcomePrompt.user(finalMessage: "Merged and closed.")])
            #expect(argv.contains("--strict-mcp-config") && argv.contains("--no-session-persistence"))
            await ProviderNameGeneratorTests.expectGone(try r.pid())
            #expect(r.registry.live.isEmpty)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theRequestsEnvironmentReachesTheProcess() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        _ = await r.generate(r.request(environment: ["CLAUDE_CONFIG_DIR": "/tmp/overlay"]))
        #expect(try r.read("config-dir") == "/tmp/overlay")
    }

    @Test(.timeLimit(.minutes(1)))
    func theRequestedModelIsPassed() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        _ = await r.generate(r.request(model: "claude-sonnet-5"))
        let argv = try r.argv()
        let model = try #require(argv.firstIndex(of: "--model"))
        #expect(argv[model + 1] == "claude-sonnet-5")
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingBinaryIsNil() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        #expect(await r.generate(r.request(binary: r.file("no-claude"))) == nil)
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
            let r = try Rig()
            defer { r.temp.remove() }
            try r.install(body)
            #expect(await r.generate() == nil, "\(body)")
            #expect(r.launched)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aNonZeroExitIsNilEvenWithAGoodAnswer() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'; exit 1")
        #expect(await r.generate() == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func chatterOnOtherLinesStillFindsTheAnswer() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.install("echo 'warning: something'; echo '\(Self.answer)'")
        #expect(await r.generate() == GeneratedName(title: "Fix It", branch: "fix-it"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aSlowClaudeTimesOutAndItsWholeGroupIsKilled() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.installSlowClaude()
        let clock = ManualClock()
        async let name = r.generate(timeout: .seconds(1), clock: clock)
        #expect(await waitFor { FileManager.default.fileExists(atPath: r.file("child").path) })
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(1))
        #expect(await name == nil)
        await ProviderNameGeneratorTests.expectGone(try r.pid())
        await ProviderNameGeneratorTests.expectGone(try #require(pid_t(try r.read("child"))))
        #expect(r.registry.live.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingKillsTheOneShot() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.installSlowClaude()
        let task = Task { await r.generate() }
        #expect(await waitFor { FileManager.default.fileExists(atPath: r.file("child").path) })
        task.cancel()
        // The frozen clock never times out: only the cancel can end it (else the time limit fails the test).
        #expect(await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() } == nil)
        await ProviderNameGeneratorTests.expectGone(try r.pid())
        await ProviderNameGeneratorTests.expectGone(try #require(pid_t(try r.read("child"))))
        #expect(r.registry.live.isEmpty)
    }

    @Test func alreadyCancelledNeverLaunches() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await r.generate()
        }
        #expect(await task.value == nil)
        #expect(!r.launched)
    }

    @Test func claudeNamesWithHaikuThroughTheSeam() async throws {
        let provider = ClaudeProvider()
        #expect(provider.namingModel(catalog: []) == "haiku")
        let r = try Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        let name = await provider.generateName(r.request(), timeout: .seconds(30), registry: r.registry)
        #expect(name == GeneratedName(title: "Fix It", branch: "fix-it"))
    }

    /// The protocol's defaults: a provider that doesn't implement naming has no model and never launches.
    @Test func aProviderWithoutNamingHasNoModelAndNoName() async throws {
        let r = try Rig()
        defer { r.temp.remove() }
        try r.install("echo '\(Self.answer)'")
        let provider = TestAliasProvider(ProviderID(rawValue: "alias"), loginScratch: r.temp.url)
        #expect(provider.namingModel(catalog: []) == nil)
        #expect(await provider.generateName(r.request(), timeout: .seconds(1), registry: r.registry) == nil)
        #expect(!r.launched)
    }
}
