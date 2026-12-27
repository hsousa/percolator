import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ClaudeLaunchTests {
    func config(_ json: String, trusted: Bool = true) throws -> (ResolvedConfig, TempDir) {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        try json.write(to: paths.configFile, atomically: true, encoding: .utf8)
        return (ConfigLoader(paths: paths).load(repositoryRoot: nil).config, temp)
    }

    @Test func newSessionUsesSessionIDAndDefaultsAddNoFlags() throws {
        let (config, temp) = try config("{}")
        defer { temp.remove() }
        let launch = ClaudeLaunch.configuration(
            binary: URL(fileURLWithPath: "/bin/claude"), conversationID: "00000000-0000-4000-8000-000000000001", resume: false, config: config, settings: nil,
            projectPath: "/code/app", workspace: URL(fileURLWithPath: "/code/app"), baseEnvironment: ["PATH": "/bin"]
        )
        #expect(launch.executable.path == "/bin/claude")
        #expect(launch.arguments == ClaudeLaunch.baseArguments + ["--session-id", "00000000-0000-4000-8000-000000000001"])
        // #1291: every thought carries a summary (the default leaves most empty).
        let display = try #require(launch.arguments.firstIndex(of: "--thinking-display"))
        #expect(launch.arguments[display + 1] == "summarized")
        #expect(launch.environment == ["PATH": "/bin", "CLAUDE_CODE_ENABLE_TODO_TOOLS": "1"])
        #expect(launch.currentDirectory.path == "/code/app")
    }

    /// #1642: `--bare` is to become the default for `-p`; piped stdio is non-interactive without it, as the Agent SDK launches.
    @Test func agentsAndProbesNeverAskForPrintMode() {
        for arguments in [ClaudeLaunch.baseArguments, ClaudeLaunch.streamArguments] {
            #expect(!arguments.contains("-p") && !arguments.contains("--print"))
            #expect(arguments.starts(with: ["--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]))
        }
    }

    @Test func resumeAndConfiguredFlags() throws {
        let (config, temp) = try config(#"""
        {"agent": {"model": "opus", "permissionMode": "acceptEdits", "appendSystemPrompt": "be brief"},
         "claude": {"settings": {"/code": "/settings/personal.json"}}}
        """#)
        defer { temp.remove() }
        let launch = ClaudeLaunch.configuration(
            binary: URL(fileURLWithPath: "/bin/claude"), conversationID: "00000000-0000-4000-8000-000000000001", resume: true, config: config, settings: nil,
            projectPath: "/code/app", workspace: URL(fileURLWithPath: "/worktrees/app/fix"), baseEnvironment: [:]
        )
        #expect(launch.arguments == ClaudeLaunch.baseArguments + [
            "--resume", "00000000-0000-4000-8000-000000000001", "--model=opus", "--permission-mode", "acceptEdits",
            "--append-system-prompt", "be brief", "--settings", "/settings/personal.json",
        ])
    }

    @Test func settingsFollowTheProjectNotTheWorktree() throws {
        let (config, temp) = try config(#"{"claude": {"settings": {"/code": "/settings/personal.json"}}}"#)
        defer { temp.remove() }
        let launch = ClaudeLaunch.configuration(
            binary: URL(fileURLWithPath: "/bin/claude"), conversationID: "00000000-0000-4000-8000-000000000001", resume: false, config: config, settings: nil,
            projectPath: "/elsewhere/app", workspace: URL(fileURLWithPath: "/code/worktree"), baseEnvironment: [:]
        )
        #expect(!launch.arguments.contains("--settings"))
    }

    @Test func environmentLayersConfigOverTheShellAndDropsNestingMarkers() throws {
        let (config, temp) = try config(#"{"env": {"A": "config", "B": "config"}, "agent": {"env": {"B": "agent"}}}"#)
        defer { temp.remove() }
        let launch = ClaudeLaunch.configuration(
            binary: URL(fileURLWithPath: "/bin/claude"), conversationID: "00000000-0000-4000-8000-000000000001", resume: false, config: config, settings: nil,
            projectPath: "/p", workspace: URL(fileURLWithPath: "/p"),
            baseEnvironment: ["A": "shell", "PATH": "/bin", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli"]
        )
        #expect(launch.environment == ["A": "config", "B": "agent", "PATH": "/bin", "CLAUDE_CODE_ENABLE_TODO_TOOLS": "1"])
    }

    @Test func taskToolsAreOnByDefaultAndEveryLayerCanTurnThemOff() throws {
        let key = "CLAUDE_CODE_ENABLE_TODO_TOOLS"
        func resolved(_ json: String) throws -> ResolvedConfig {
            ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data(json.utf8)))
        }
        let empty = try resolved("{}")
        #expect(ClaudeLaunch.environment(base: [:], config: empty)[key] == "1")
        #expect(ClaudeLaunch.environment(base: [key: "0"], config: empty)[key] == "0")
        #expect(ClaudeLaunch.environment(base: [:], config: empty, accountOverlay: [key: "0"])[key] == "0")
        #expect(ClaudeLaunch.environment(base: [:], config: try resolved(#"{"env": {"CLAUDE_CODE_ENABLE_TODO_TOOLS": "0"}}"#))[key] == "0")
        #expect(ClaudeLaunch.environment(base: [:], config: try resolved(#"{"agent": {"env": {"CLAUDE_CODE_ENABLE_TODO_TOOLS": "0"}}}"#))[key] == "0")
    }

    @Test func binaryComesFromConfigElseThePath() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let bin = temp.url.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let claude = bin.appending(path: "claude")
        try FakeExecutable.install("#!/bin/sh\n", at: claude)

        #expect(ClaudeLaunch.resolveBinary(configured: nil, environment: ["PATH": "/nope:\(bin.path)"])?.path == claude.path)
        #expect(ClaudeLaunch.resolveBinary(configured: claude.path, environment: [:])?.path == claude.path)
        #expect(ClaudeLaunch.resolveBinary(configured: "/nope/claude", environment: ["PATH": bin.path]) == nil)
        #expect(ClaudeLaunch.resolveBinary(configured: nil, environment: ["PATH": "/nope"]) == nil)
    }

    @Test func theModelIsASingleArgumentSoADashValueCannotBecomeAFlag() throws {
        let (config, temp) = try config(#"{"agent": {"model": "--dangerously-skip-permissions"}}"#)
        defer { temp.remove() }
        let launch = ClaudeLaunch.configuration(
            binary: URL(fileURLWithPath: "/bin/claude"), conversationID: "00000000-0000-4000-8000-000000000001", resume: false, config: config, settings: nil,
            projectPath: "/code/app", workspace: URL(fileURLWithPath: "/w"), baseEnvironment: [:]
        )
        #expect(launch.arguments.suffix(3) == ["--session-id", "00000000-0000-4000-8000-000000000001", "--model=--dangerously-skip-permissions"])
        #expect(!launch.arguments.contains("--dangerously-skip-permissions"))
    }

    @Test func idleTimeoutIsClampedToAMinimum() throws {
        let (tiny, temp) = try config(#"{"agent": {"idleTimeoutSeconds": 1}}"#)
        defer { temp.remove() }
        #expect(tiny.idleTimeoutSeconds == ResolvedConfig.minimumIdleTimeoutSeconds)
        let (negative, other) = try config(#"{"agent": {"idleTimeoutSeconds": -5}}"#)
        defer { other.remove() }
        #expect(negative.idleTimeoutSeconds == ResolvedConfig.minimumIdleTimeoutSeconds)
        let (long, third) = try config(#"{"agent": {"idleTimeoutSeconds": 600}}"#)
        defer { third.remove() }
        #expect(long.idleTimeoutSeconds == 600)
    }

    @Test func sessionIDsMustBeUUIDs() throws {
        #expect(ClaudeLaunch.isValidSessionID("00000000-0000-4000-8000-000000000001"))
        for bad in ["", "abc", "--evil", "../../etc/passwd", "00000000-0000-4000-8000-00000000000g", "00000000-0000-4000-8000-0000000000011"] {
            #expect(!ClaudeLaunch.isValidSessionID(bad), "\(bad)")
        }
        let (config, temp) = try config("{}")
        defer { temp.remove() }
        let launch = ClaudeLaunch.configuration(
            binary: URL(fileURLWithPath: "/bin/claude"), conversationID: "--evil", resume: true, config: config, settings: nil,
            projectPath: "/code/app", workspace: URL(fileURLWithPath: "/w"), baseEnvironment: [:]
        )
        let tail = Array(launch.arguments.suffix(2))
        #expect(tail[0] == "--session-id")
        #expect(ClaudeLaunch.isValidSessionID(tail[1]))
        #expect(!launch.arguments.contains("--evil") && !launch.arguments.contains("--resume"))
        #expect(ClaudeTranscripts.find(sessionID: "../../etc/passwd", workspace: temp.url, environment: ["CLAUDE_CONFIG_DIR": temp.url.path]) == nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct ClaudeTranscriptsTests {
    @Test func folderNameReplacesEverythingButLettersAndDigits() {
        #expect(ClaudeTranscripts.folderName(forWorkspace: URL(fileURLWithPath: "/nonexistent-root/x.y_z/a b")) == "-nonexistent-root-x-y-z-a-b")
    }

    @Test func configDirectoryHonorsClaudeConfigDir() {
        #expect(ClaudeTranscripts.configDirectory(environment: ["CLAUDE_CONFIG_DIR": "/c", "HOME": "/h"]).path == "/c")
        #expect(ClaudeTranscripts.configDirectory(environment: ["HOME": "/h"]).path == "/h/.claude")
    }

    @Test func theScanOfEveryFolderCanBeSkipped() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let environment = ["CLAUDE_CONFIG_DIR": temp.url.path]
        let workspace = temp.url.appending(path: "work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let elsewhere = temp.url.appending(path: "projects/-somewhere-else", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let id = "00000000-0000-4000-8000-000000000001"
        try Data().write(to: elsewhere.appending(path: "\(id).jsonl"))
        // Only the workspace's own folder is looked at; the transcript in another folder is found only by the full scan.
        #expect(ClaudeTranscripts.find(sessionID: id, workspace: workspace, environment: environment, searchAllFolders: false) == nil)
        #expect(ClaudeTranscripts.find(sessionID: id, workspace: workspace, environment: environment, searchAllFolders: true) != nil)
        let own = temp.url.appending(path: "projects/\(ClaudeTranscripts.folderName(forWorkspace: workspace))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try Data().write(to: own.appending(path: "\(id).jsonl"))
        #expect(ClaudeTranscripts.find(sessionID: id, workspace: workspace, environment: environment, searchAllFolders: false) != nil)
    }

    @Test func theBinaryIsFoundOnAPATHSetInTrustedConfigEnv() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let bin = temp.url.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let claude = bin.appending(path: "claude")
        try FakeExecutable.install("#!/bin/sh\n", at: claude)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        try #"{"env": {"PATH": "\#(bin.path)"}}"#.write(to: paths.configFile, atomically: true, encoding: .utf8)
        let config = ConfigLoader(paths: paths).load(repositoryRoot: nil).config
        // The shell's PATH has no claude; the one from config env is what the agent gets, so it is what is searched.
        let environment = ClaudeLaunch.environment(base: ["PATH": "/nope"], config: config)
        #expect(ClaudeLaunch.resolveBinary(configured: config.claudeBinaryPath, environment: environment)?.path == claude.path)
    }

    @Test func findsTheWorkspaceFolderThenAnyFolder() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let environment = ["CLAUDE_CONFIG_DIR": temp.url.path]
        let workspace = temp.url.appending(path: "work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let projects = temp.url.appending(path: "projects", directoryHint: .isDirectory)

        #expect(ClaudeTranscripts.find(sessionID: "00000000-0000-4000-8000-000000000001", workspace: workspace, environment: environment) == nil)

        let elsewhere = projects.appending(path: "-somewhere-else", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data().write(to: elsewhere.appending(path: "00000000-0000-4000-8000-000000000001.jsonl"))
        #expect(ClaudeTranscripts.find(sessionID: "00000000-0000-4000-8000-000000000001", workspace: workspace, environment: environment)?.lastPathComponent == "00000000-0000-4000-8000-000000000001.jsonl")

        let own = projects.appending(path: ClaudeTranscripts.folderName(forWorkspace: workspace), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try Data().write(to: own.appending(path: "00000000-0000-4000-8000-000000000001.jsonl"))
        #expect(ClaudeTranscripts.find(sessionID: "00000000-0000-4000-8000-000000000001", workspace: workspace, environment: environment)?.deletingLastPathComponent().lastPathComponent
            == ClaudeTranscripts.folderName(forWorkspace: workspace))
    }
}

@Suite(.timeLimit(.minutes(1))) struct ShellEnvironmentTests {
    /// A stand-in login shell: ignores `-l -i -c`, prints startup noise, exports a variable, runs the command.
    func fakeShell(in temp: TempDir, body: String) throws -> String {
        let shell = temp.url.appending(path: "fake-shell")
        try FakeExecutable.install("#!/bin/sh\n\(body)\n", at: shell)
        return shell.path
    }

    @Test func parsesNulSeparatedEntries() {
        let data = Data("A=1\0B=x=y\0MULTI=line1\nline2\0=bad\0".utf8)
        #expect(ShellEnvironment.parse(data) == ["A": "1", "B": "x=y", "MULTI": "line1\nline2"])
    }

    @Test(.timeLimit(.minutes(1)))
    func capturesWhatTheShellsStartupFilesExport() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let shell = try fakeShell(in: temp, body: #"echo "rc noise"; export FROM_RC="yes"; printf 'no newline'; eval "$4""#)
        let environment = await ShellEnvironment(shell: shell).capture()
        #expect(environment?["FROM_RC"] == "yes")
        #expect(environment?["SHELL"] == shell)
        #expect(environment?["HOME"] == NSHomeDirectory())
    }

    @Test(.timeLimit(.minutes(1)))
    func aHangingShellFallsBackAfterTheTimeout() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        // Only the timeout (advanced below) can end the capture before the time limit (#402).
        let shell = try fakeShell(in: temp, body: "sleep 600")
        let clock = ManualClock()
        async let environment = ShellEnvironment(shell: shell, timeout: .milliseconds(300), clock: clock).environment()
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(300))
        #expect(await environment == ShellEnvironment.fallback())
    }

    @Test(.timeLimit(.minutes(1)))
    func aDetachedHolderOfStdoutDoesNotDefeatTheTimeout() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let pidFile = temp.url.appending(path: "holder.pid").path
        let shell = try fakeShell(in: temp, body: """
        perl -e 'use POSIX; setsid(); sleep 60' &
        echo $! > '\(pidFile)'
        exit 0
        """)
        defer {
            if let text = try? String(contentsOfFile: pidFile, encoding: .utf8),
               let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) { kill(pid, SIGKILL) }
        }
        // The holder outlives the output's end: only the timeout (advanced below) ends the capture (#402).
        let clock = ManualClock()
        async let environment = ShellEnvironment(shell: shell, timeout: .milliseconds(500), clock: clock).environment()
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(500))
        #expect(await environment == ShellEnvironment.fallback())
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentCallsShareOneCapture() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let spawns = temp.url.appending(path: "spawns").path
        let shell = try fakeShell(in: temp, body: #"echo x >> "${0%/*}/spawns"; sleep 0.3; eval "$4""#) // `spawns`, beside it
        let environment = ShellEnvironment(shell: shell)
        async let a = environment.environment()
        async let b = environment.environment()
        async let c = environment.environment()
        let results = await [a, b, c]
        #expect(results[0] == results[1] && results[1] == results[2])
        _ = await environment.environment()
        let count = try String(contentsOfFile: spawns, encoding: .utf8).split(separator: "\n").count
        #expect(count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func dropsSeedDerivedVariablesAndTheDumbTerminal() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let shell = try fakeShell(in: temp, body: #"export OLDPWD=/x SHLVL=3 PWD=/y; eval "$4""#)
        let environment = await ShellEnvironment(shell: shell).capture()
        for junk in ["PWD", "OLDPWD", "SHLVL", "_"] { #expect(environment?[junk] == nil) }
        #expect(environment?["TERM"] == "xterm-256color")
    }
}

extension ShellEnvironmentTests {
    @Test(.timeLimit(.minutes(1)))
    func aNonZeroExitIsAFailedCapture() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let shell = try fakeShell(in: temp, body: #"eval "$4"; exit 3"#)
        #expect(await ShellEnvironment(shell: shell).capture() == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func invalidBase64IsAFailedCapture() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let shell = try fakeShell(in: temp, body: "printf '\\n%s!!not base64!!\\n' \(ShellEnvironment.marker)")
        let environment = ShellEnvironment(shell: shell)
        #expect(await environment.capture() == nil)
        #expect(await environment.environment() == ShellEnvironment.fallback())
    }

    @Test(.timeLimit(.minutes(1)))
    func aDescendantHoldingStdoutDoesNotDiscardAGoodCapture() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        // The descendant outlives the time limit and the timeout never fires (frozen clock): a capture that waited for the
        // output to end runs into the time limit (#402).
        let shell = try fakeShell(in: temp, body: #"export FROM_RC=yes; sleep 600 & eval "$4"; exit 0"#)
        let environment = await ShellEnvironment(shell: shell, clock: ManualClock()).capture()
        #expect(environment?["FROM_RC"] == "yes")
    }

    @Test(.timeLimit(.minutes(1)))
    func aCancelledCaptureStillKillsTheShell() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let pidFile = temp.url.appending(path: "shell.pid").path
        let shell = try fakeShell(in: temp, body: #"echo $$ > "${0%/*}/shell.pid"; sleep 30"#) // `pidFile`, beside it
        let task = Task { await ShellEnvironment(shell: shell).capture() }
        var pid: pid_t?
        _ = await waitFor {
            pid = (try? String(contentsOfFile: pidFile, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return pid != nil
        }
        let shellPID = try #require(pid)
        defer { kill(shellPID, SIGKILL) }
        task.cancel()
        #expect(await task.value == nil)
        #expect(await waitFor { kill(shellPID, 0) != 0 })
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedCaptureIsRetriedAfterTheRetryInterval() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let flag = temp.url.appending(path: "ran").path
        // Fails (exit 1) the first time, works afterwards.
        let shell = try fakeShell(in: temp, body: #"if [ ! -e '\#(flag)' ]; then touch '\#(flag)'; exit 1; fi; export FROM_RC=yes; eval "$4""#)
        let clock = TestClock()
        let environment = ShellEnvironment(shell: shell, startupFiles: [], retryAfter: .seconds(30), now: { clock.now })
        #expect(await environment.environment() == ShellEnvironment.fallback())
        clock.advance(.seconds(29))  // still inside the retry interval: no respawn
        #expect(await environment.environment() == ShellEnvironment.fallback())
        clock.advance(.seconds(2))
        #expect(await environment.environment()["FROM_RC"] == "yes")
    }

    /// A capture that fails after one succeeded keeps the last good environment (#1116): the fallback's PATH lacks the
    /// person's tools, so a transient failure (a hung directory service) would otherwise hide every agent CLI.
    @Test(.timeLimit(.minutes(1)))
    func aFailedCaptureKeepsTheLastGoodEnvironment() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let flag = temp.url.appending(path: "ran").path
        // Works the first time, fails (exit 1) afterwards.
        let shell = try fakeShell(in: temp, body: #"if [ -e '\#(flag)' ]; then exit 1; fi; touch '\#(flag)'; export FROM_RC=yes; eval "$4""#)
        let clock = TestClock()
        let environment = ShellEnvironment(shell: shell, startupFiles: [], maxAge: .seconds(60), now: { clock.now })
        #expect(await environment.environment()["FROM_RC"] == "yes")
        clock.advance(.seconds(61))
        #expect(await environment.environment()["FROM_RC"] == "yes")
        let known = await environment.known()
        #expect(known.environment["FROM_RC"] == "yes")
        #expect(known.failure == .exited(.exited(1)))
        // Failing again (past `retryAfter`) still serves the last good one, not the failed capture's own fallback.
        clock.advance(.seconds(31))
        #expect(await environment.environment()["FROM_RC"] == "yes")
    }

    /// The fallback PATH adds the version-manager shim directories that exist (#1116), in front of the system ones.
    @Test func theFallbackAddsVersionManagerShimsThatExist() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let home = temp.url.path
        try FileManager.default.createDirectory(atPath: home + "/.local/share/mise/shims", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: home + "/.volta/bin", withIntermediateDirectories: true)
        let path = try #require(ShellEnvironment.fallback(home: home)["PATH"]).split(separator: ":").map(String.init)
        #expect(path.contains(home + "/.local/share/mise/shims"))
        #expect(path.contains(home + "/.volta/bin"))
        #expect(!path.contains(home + "/.asdf/shims"))
        #expect(try #require(path.firstIndex(of: home + "/.local/share/mise/shims")) < #require(path.firstIndex(of: "/usr/bin")))
        #expect(path.first == home + "/.local/bin")
    }

    /// `known()` never runs the shell: the fallback (not current) before any capture, then the capture, current until
    /// it ages past `maxAge`.
    @Test(.timeLimit(.minutes(1)))
    func knownNeverWaitsAndSaysWhetherTheCaptureIsCurrent() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let spawns = temp.url.appending(path: "spawns").path
        let shell = try fakeShell(in: temp, body: #"echo x >> '\#(spawns)'; export FROM_RC=yes; eval "$4""#)
        let clock = TestClock()
        let environment = ShellEnvironment(shell: shell, startupFiles: [], maxAge: .seconds(60), now: { clock.now })
        let before = await environment.known()
        #expect(before.environment == ShellEnvironment.fallback())
        #expect(!before.isCurrent)
        #expect(!FileManager.default.fileExists(atPath: spawns))
        _ = await environment.environment()
        let after = await environment.known()
        #expect(after.environment["FROM_RC"] == "yes")
        #expect(after.isCurrent)
        clock.advance(.seconds(61))
        let stale = await environment.known()
        #expect(stale.environment["FROM_RC"] == "yes")
        #expect(!stale.isCurrent)
        let count = try String(contentsOfFile: spawns, encoding: .utf8).split(separator: "\n").count
        #expect(count == 1)
    }
}

/// A clock the test moves by hand, for `ShellEnvironment`'s cache and retry ages.
final class TestClock: Sendable {
    private let instant = Mutex(ContinuousClock.now)
    var now: ContinuousClock.Instant { instant.withLock { $0 } }
    func advance(_ by: Duration) { instant.withLock { $0 = $0.advanced(by: by) } }
}

@Suite(.timeLimit(.minutes(1))) struct ShellEnvironmentRefreshTests {
    /// A shell that exports whatever `$HOME/.marker` holds, and counts its spawns.
    func fixture() throws -> (temp: TempDir, shell: String, rc: URL, spawns: String) {
        let temp = try TempDir()
        let rc = temp.url.appending(path: ".zshrc")
        try "one".write(to: rc, atomically: true, encoding: .utf8)
        let spawns = temp.url.appending(path: "spawns").path
        let shell = temp.url.appending(path: "fake-shell")
        // Paths from $0 (the shell sits beside both), so every fixture shares one executable.
        let body = #"echo x >> "${0%/*}/spawns"; export FROM_RC="$(cat "${0%/*}/.zshrc")"; eval "$4""#
        try FakeExecutable.install("#!/bin/sh\n\(body)\n", at: shell)
        return (temp, shell.path, rc, spawns)
    }

    func spawnCount(_ path: String) -> Int {
        ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    @Test(.timeLimit(.minutes(1)))
    func aChangedStartupFileTriggersANewCapture() async throws {
        let f = try fixture()
        defer { f.temp.remove() }
        let environment = ShellEnvironment(shell: f.shell, startupFiles: [f.rc])
        #expect(await environment.environment()["FROM_RC"] == "one")
        #expect(await environment.environment()["FROM_RC"] == "one")
        #expect(spawnCount(f.spawns) == 1)

        try "two".write(to: f.rc, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: f.rc.path)
        #expect(await environment.environment()["FROM_RC"] == "two")
        #expect(spawnCount(f.spawns) == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewStartupFileTriggersANewCapture() async throws {
        let f = try fixture()
        defer { f.temp.remove() }
        let late = f.temp.url.appending(path: ".zprofile")
        let environment = ShellEnvironment(shell: f.shell, startupFiles: [f.rc, late])
        _ = await environment.environment()
        try "x".write(to: late, atomically: true, encoding: .utf8)
        _ = await environment.environment()
        #expect(spawnCount(f.spawns) == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func anOldCaptureIsRefreshedEvenWithoutAFileChange() async throws {
        let f = try fixture()
        defer { f.temp.remove() }
        let environment = ShellEnvironment(shell: f.shell, startupFiles: [f.rc], maxAge: .milliseconds(100))
        _ = await environment.environment()
        try await Task.sleep(for: .milliseconds(300))
        _ = await environment.environment()
        #expect(spawnCount(f.spawns) == 2)
    }
}
