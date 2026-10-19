import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite struct LoginTerminalEnvironmentTests {
    @Test func theLoginEnvironmentIsTheShellsWithTheOverlayAndWithoutNestingMarkers() {
        let environment = TerminalLaunch.loginEnvironment(
            base: ["PATH": "/usr/bin", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", AccountEnvironment.configVariable: "/elsewhere"],
            accountOverlay: [AccountEnvironment.configVariable: "/acct/config", AccountEnvironment.credentialVariable: "/acct"]
        )
        #expect(environment["PATH"] == "/usr/bin")
        #expect(environment["CLAUDECODE"] == nil)
        #expect(environment["CLAUDE_CODE_ENTRYPOINT"] == nil)
        #expect(environment[AccountEnvironment.configVariable] == "/acct/config")
        #expect(environment[AccountEnvironment.credentialVariable] == "/acct")
        #expect(environment["TERM_PROGRAM"] == "Percolator")
    }

    /// The daemon's own process environment never reaches a login terminal: only the shell environment the supervisor is
    /// given, plus the account overlay. Its process group is registered while it runs and gone once it is closed.
    @Test(.timeLimit(.minutes(1)))
    func theLoginTerminalGetsTheShellEnvironmentNotTheDaemonsAndIsRegistered() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let sentinelName = "PERCOLATOR_TEST_DAEMON_SENTINEL_\(UInt32.random(in: 0 ... .max))"
        let sentinelValue = "daemon-only-\(UUID().uuidString)"
        setenv(sentinelName, sentinelValue, 1)
        defer { unsetenv(sentinelName) }
        #expect(ProcessInfo.processInfo.environment[sentinelName] == sentinelValue)

        let home = f.temp.url.path
        let registry = ProcessGroupRegistry()
        let terminals = TerminalSupervisor(
            store: f.store, configs: ProjectConfigs(loader: ConfigLoader(paths: f.paths), worktrees: WorktreeService()),
            environment: { ["PATH": "/usr/bin:/bin", "HOME": home, "SHELL_ONLY": "from-the-login-shell", "CLAUDECODE": "nested-marker"] },
            shell: f.shell.executable, registry: registry, paths: f.paths, now: { ManagerFixture.now }
        )
        defer { Task { await terminals.shutdown() } }
        let shell = f.shell.executable
        let service = AccountService(
            store: f.accounts, state: f.store, terminals: terminals, sessions: f.manager, runner: ProcessRunner(),
            binary: { shell }, hostID: ManagerFixture.host
        )
        let work = try await f.accounts.create(label: "Work")

        let info = try await service.loginTerminal(work.id, cols: 80, rows: 24)
        #expect(registry.live.count == 1)
        let watch = LoginWatch(try await terminals.attach(info.id))
        #expect(await watch.probe.waitFor("READY"))
        for line in ["env \(sentinelName)", "env CLAUDECODE", "env SHELL_ONLY", "env \(AccountEnvironment.configVariable)",
                     "env \(AccountEnvironment.credentialVariable)", "echo END-OF-ENV"] {
            _ = await terminals.write(Data("\(line)\n".utf8), to: info.id)
        }
        #expect(await watch.probe.waitFor("END-OF-ENV"))
        let output = watch.probe.transcript
        #expect(!output.contains(sentinelValue))
        #expect(!output.contains("nested-marker"))
        #expect(output.contains("from-the-login-shell"))
        #expect(output.contains(await f.accounts.configDirectory(work.id).path))
        #expect(output.contains(await f.accounts.credentialDirectory(work.id).path))

        try await terminals.close(info.id)
        #expect(await TerminalProbe.eventually { registry.live.isEmpty })
        // Nothing went through the fixture's own registry.
        #expect(f.registry.live.isEmpty)
    }
}
