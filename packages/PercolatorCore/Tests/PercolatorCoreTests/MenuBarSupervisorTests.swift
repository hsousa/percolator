import Darwin
import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct MenuBarSupervisorTests {
    /// A stand-in helper app executable driven through files in `directory`.
    struct FakeHelper {
        let directory: URL
        var executable: URL { directory.appending(path: "helper") }

        init(directory: URL, mode: String) throws {
            self.directory = directory
            let script = """
            #!/bin/sh
            dir="$(dirname "$0")"
            echo $$ >> "$dir/launches"
            printf '%s' "$PERCOLATOR_HOME" > "$dir/env"
            env > "$dir/env-all.tmp" && mv "$dir/env-all.tmp" "$dir/env-all"
            if [ "$(cat "$dir/mode")" = fail ]; then exit 3; fi
            if [ "$(cat "$dir/mode")" = mismatch ]; then exit 76; fi
            if [ "$(cat "$dir/mode")" = clean ]; then exit 0; fi
            if [ "$(cat "$dir/mode")" = chatty ]; then
                yes | head -c 300000
                touch "$dir/chatted"
            fi
            while [ ! -f "$dir/exit-now" ]; do sleep 0.05; done
            rm -f "$dir/exit-now"
            exit 1
            """
            try FakeExecutable.install(script, at: executable)
            try setMode(mode)
        }

        func setMode(_ mode: String) throws { try mode.write(to: directory.appending(path: "mode"), atomically: true, encoding: .utf8) }
        func exitNow() throws { try Data().write(to: directory.appending(path: "exit-now")) }
        var pids: [pid_t] {
            ((try? String(contentsOf: directory.appending(path: "launches"), encoding: .utf8)) ?? "")
                .split(separator: "\n").compactMap { pid_t($0) }
        }
        var environmentHome: String? { try? String(contentsOf: directory.appending(path: "env"), encoding: .utf8) }
        var environmentDump: String? { try? String(contentsOf: directory.appending(path: "env-all"), encoding: .utf8) }
        var chatted: Bool { FileManager.default.fileExists(atPath: directory.appending(path: "chatted").path) }
    }

    final class Logs: Sendable {
        let lines = Mutex<[String]>([])
        let levels = Mutex<[MenuBarLogLevel]>([])
        func record(_ level: MenuBarLogLevel, _ line: String) {
            lines.withLock { $0.append(line) }
            levels.withLock { $0.append(level) }
        }
    }

    func supervisor(
        _ helper: FakeHelper, clock: ManualClock, logs: Logs = Logs(), home: String = "/tmp/pc-home",
        registry: ProcessGroupRegistry = ProcessGroupRegistry(), outputHighWater: Int = ManagedProcess.defaultOutputHighWater
    ) -> MenuBarSupervisor<ManualClock> {
        MenuBarSupervisor(
            executable: helper.executable,
            environment: MenuBarSupervisor<ManualClock>.environment(from: [
                "PERCOLATOR_HOME": home, "PATH": "/usr/bin:/bin", "PERCOLATOR_TEST_SECRET": "leak"
            ]),
            workingDirectory: helper.directory, registry: registry, clock: clock, log: logs.record, outputHighWater: outputHighWater
        )
    }

    @Test func theBackoffDoublesToAMinuteAndResetsAfterALongRun() {
        var backoff = RelaunchBackoff()
        let short: Duration = .seconds(2)
        #expect((0..<8).map { _ in backoff.delay(afterRunning: short) } == [1, 2, 4, 8, 16, 32, 60, 60].map { Duration.seconds($0) })
        #expect(backoff.delay(afterRunning: .seconds(60)) == .seconds(1))
        #expect(backoff.delay(afterRunning: .seconds(59)) == .seconds(2))
    }

    @Test func theHelperGetsOnlyTheKeysItNeeds() {
        let daemon = ["HOME": "/Users/me", "USER": "me", "LOGNAME": "me", "TMPDIR": "/tmp/x", "PATH": "/usr/bin", "LANG": "en_GB.UTF-8",
                      "PERCOLATOR_HOME": "/tmp/h", "CLAUDE_CONFIG_DIR": "/secret", "SSH_AUTH_SOCK": "/s"]
        #expect(MenuBarSupervisor<ContinuousClock>.environment(from: daemon) == [
            "HOME": "/Users/me", "USER": "me", "LOGNAME": "me", "TMPDIR": "/tmp/x", "PATH": "/usr/bin", "LANG": "en_GB.UTF-8",
            "PERCOLATOR_HOME": "/tmp/h"
        ])
        #expect(MenuBarSupervisor<ContinuousClock>.environment(from: ["HOME": "/Users/me"])["PERCOLATOR_HOME"] == nil)
    }

    @Test(.timeLimit(.minutes(1))) func theHelperRunsInItsOwnGroupWithItsEnvironment() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let helper = try FakeHelper(directory: temp.url, mode: "stay")
        let registry = ProcessGroupRegistry()
        let supervisor = supervisor(helper, clock: ManualClock(), home: "/tmp/pc-x", registry: registry)
        await supervisor.start()
        #expect(await pollUntil { helper.environmentHome == "/tmp/pc-x" })
        #expect(await pollUntil { helper.environmentDump != nil })
        let dump = try #require(helper.environmentDump)
        #expect(dump.contains("PERCOLATOR_HOME=/tmp/pc-x"))
        #expect(!dump.contains("PERCOLATOR_TEST_SECRET"))
        let pid = try #require(helper.pids.first)
        #expect(getpgid(pid) == pid)
        // Registered like every other child, so the shutdown watchdog and the ledger cover it. The parent registers after
        // the spawn returns, so the child can be writing its files before that.
        #expect(await pollUntil { registry.live.contains(pid) })
        await supervisor.stop()
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        #expect(await pollUntil { !registry.live.contains(pid) })
    }

    @Test(.timeLimit(.minutes(1))) func anExitingHelperIsRelaunchedWithBackoffNeverInATightLoop() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let helper = try FakeHelper(directory: temp.url, mode: "fail")
        let clock = ManualClock()
        let logs = Logs()
        let supervisor = supervisor(helper, clock: clock, logs: logs)
        await supervisor.start()
        for expected in [1, 2, 4, 8, 16, 32, 60, 60] {
            await clock.waitForSleepers(1)
            // Sleeping, not launching: one launch per elapsed delay.
            #expect(await supervisor.delays.last == .seconds(expected))
            #expect(await supervisor.launches == (await supervisor.delays.count))
            clock.advance(by: .seconds(expected))
        }
        await supervisor.stop()
        #expect(logs.lines.withLock { $0 }.contains { $0.contains("exited") })
        #expect(logs.levels.withLock { $0 }.allSatisfy { $0 == .error })
    }

    /// A helper that quits cleanly (exit 0: the daemon's quit notice, orphaned, no answer at startup) is relaunched like
    /// any exit, but logged as a notice: an error line on every normal quit would hide a helper that really vanished.
    @Test(.timeLimit(.minutes(1))) func aCleanExitIsRelaunchedAndLoggedAsANotice() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let helper = try FakeHelper(directory: temp.url, mode: "clean")
        let clock = ManualClock()
        let logs = Logs()
        let supervisor = supervisor(helper, clock: clock, logs: logs)
        await supervisor.start()
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(1))
        await clock.waitForSleepers(1)
        #expect(await supervisor.delays == [1, 2].map { Duration.seconds($0) })
        #expect(helper.pids.count == 2)
        #expect(logs.levels.withLock { $0 } == [.notice, .notice])
        await supervisor.stop()
    }

    /// A helper that exits 76 (`EX_PROTOCOL`, what older helpers exit with after a version mismatch) is relaunched
    /// with the same backoff as any other exit (#1165): the mismatch may be an older daemon still on the socket during
    /// a replace, so giving up would leave no menu bar icon for the rest of the daemon's life.
    @Test(.timeLimit(.minutes(1))) func aHelperThatExitsWithAVersionMismatchIsRelaunchedWithBackoff() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let helper = try FakeHelper(directory: temp.url, mode: "mismatch")
        let clock = ManualClock()
        let logs = Logs()
        let supervisor = supervisor(helper, clock: clock, logs: logs)
        await supervisor.start()
        for expected in [1, 2, 4] {
            await clock.waitForSleepers(1)
            #expect(await supervisor.delays.last == .seconds(expected))
            #expect(await supervisor.isRunning)
            clock.advance(by: .seconds(expected))
        }
        await clock.waitForSleepers(1)
        #expect(await supervisor.launches == 4)
        #expect(helper.pids.count == 4)
        #expect(logs.lines.withLock { $0 }.allSatisfy { $0.contains("exited") && $0.contains("relaunching") })
        #expect(logs.levels.withLock { $0 }.allSatisfy { $0 == .error })
        await supervisor.stop()
    }

    @Test(.timeLimit(.minutes(1))) func aLongRunResetsTheBackoff() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let helper = try FakeHelper(directory: temp.url, mode: "fail")
        let clock = ManualClock()
        let supervisor = supervisor(helper, clock: clock)
        await supervisor.start()
        for delay in [1, 2] {
            await clock.waitForSleepers(1)
            clock.advance(by: .seconds(delay))
        }
        await clock.waitForSleepers(1)  // after the third launch: 4 s
        try helper.setMode("stay")
        clock.advance(by: .seconds(4))
        #expect(await pollUntil { helper.pids.count == 4 })
        clock.advance(by: .seconds(61))  // the helper stays up past a minute
        try helper.exitNow()
        await clock.waitForSleepers(1)
        #expect(await supervisor.delays == [1, 2, 4, 1].map { Duration.seconds($0) })
        await supervisor.stop()
    }

    @Test(.timeLimit(.minutes(1))) func stoppingEndsTheHelperAndNeverRelaunchesIt() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let helper = try FakeHelper(directory: temp.url, mode: "stay")
        let supervisor = supervisor(helper, clock: ManualClock())
        await supervisor.start()
        #expect(await pollUntil { helper.pids.count == 1 })
        await supervisor.stop()
        // `stop` waited for the loop: nothing can launch any more.
        #expect(await !supervisor.isRunning)
        #expect(await supervisor.launches == 1)
        #expect(await supervisor.delays.isEmpty)
        await supervisor.start()  // no-op after stop
        #expect(await supervisor.launches == 1)
    }

    @Test(.timeLimit(.minutes(1))) func stoppingDuringTheBackoffNeverRelaunches() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let helper = try FakeHelper(directory: temp.url, mode: "fail")
        let clock = ManualClock()
        let supervisor = supervisor(helper, clock: clock)
        await supervisor.start()
        await clock.waitForSleepers(1)
        await supervisor.stop()
        clock.advance(by: .seconds(120))
        #expect(await !supervisor.isRunning)
        #expect(await supervisor.launches == 1)
        #expect(helper.pids.count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func aMissingHelperIsLoggedOnceAndNeverLaunched() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let logs = Logs()
        let supervisor = MenuBarSupervisor(
            executable: temp.url.appending(path: "nope.app/Contents/MacOS/nope"), environment: [:], workingDirectory: temp.url,
            registry: ProcessGroupRegistry(), clock: ManualClock(), log: logs.record
        )
        await supervisor.start()
        #expect(await pollUntil { await !supervisor.isRunning })
        await supervisor.start()
        #expect(await pollUntil { await !supervisor.isRunning })
        #expect(logs.lines.withLock { $0 }.count == 1)
        #expect(logs.lines.withLock { $0 }.first?.contains("nope") == true)
        #expect(await supervisor.launches == 0)
        await supervisor.stop()  // safe after giving up
    }

    @Test(.timeLimit(.minutes(1))) func aNonExecutableHelperIsLoggedOnceAndNeverLaunched() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let path = temp.url.appending(path: "plain")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path.path)
        let logs = Logs()
        let supervisor = MenuBarSupervisor(
            executable: path, environment: [:], workingDirectory: temp.url, registry: ProcessGroupRegistry(), clock: ManualClock(), log: logs.record
        )
        await supervisor.start()
        #expect(await pollUntil { await !supervisor.isRunning })
        #expect(logs.lines.withLock { $0 } == ["menu bar helper missing or not executable: \(path.path)"])
        #expect(logs.levels.withLock { $0 } == [.error])
        #expect(await supervisor.launches == 0)
    }

    @Test(.timeLimit(.minutes(1))) func theHelpersOutputIsDrainedSoItNeverBlocks() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let helper = try FakeHelper(directory: temp.url, mode: "chatty")
        // 300 KB of output against a 1 KB buffer and the 64 KB pipe: it only finishes writing if something reads.
        let supervisor = supervisor(helper, clock: ManualClock(), outputHighWater: 1024)
        await supervisor.start()
        #expect(await pollUntil { helper.chatted })
        await supervisor.stop()
    }
}
