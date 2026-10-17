import Darwin
import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

@Suite struct ProcessGroupLedgerTests {
    private struct Rig {
        let temp: TempDir
        var file: URL { temp.url.appending(path: "process-groups.json") }
        init() throws { temp = try TempDir() }
        func ledger(bootTime: @escaping @Sendable () -> Int = ProcessGroupLedger.currentBootTime) -> ProcessGroupLedger {
            ProcessGroupLedger(url: file, bootTime: bootTime)
        }
        /// The groups on disk, or nil when the file is missing or unreadable.
        func recorded() -> [Int32]? {
            guard let data = try? Data(contentsOf: file),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return (object["groups"] as? [Int])?.map { Int32($0) }
        }
    }

    /// A leader plus a child in its group. Killed members linger as zombies until reaped, so a group is only
    /// observably gone a moment after the leader is.
    private func launchSleep(registry: ProcessGroupRegistry, script: String = "sleep 60 & sleep 60") throws -> ManagedProcess {
        try ManagedProcess.launch(ProcessConfiguration(
            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"],
            currentDirectory: URL(fileURLWithPath: "/")
        ), registry: registry)
    }

    private func groupExists(_ group: pid_t) -> Bool {
        kill(-group, 0) == 0
    }

    private func groupEventuallyGone(_ group: pid_t) async -> Bool {
        await TerminalProbe.eventually { kill(-group, 0) == -1 && errno == ESRCH }
    }

    /// Records every call and answers like a live group (so a SIGKILL "succeeds").
    private final class Signals: Sendable {
        let calls = Mutex<[[Int32]]>([])
        func send(_ pid: pid_t, _ signal: Int32) -> Int32 {
            calls.withLock { $0.append([pid, signal]) }
            return 0
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func recordThenReapKillsALiveGroupAndEmptiesTheFile() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let registry = ProcessGroupRegistry()
        let process = try launchSleep(registry: registry)
        rig.ledger().record(registry.live)

        let killed = rig.ledger().reapOrphans()
        #expect(killed == [process.pid])
        #expect(await process.waitForExit() == .signaled(SIGKILL))
        #expect(rig.recorded() == [])
        #expect(rig.ledger().reapOrphans().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aGroupThatIsAlreadyEmptyIsProbedButNeverKilled() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.ledger().record([424_242])
        let signals = Signals()
        let killed = rig.ledger().reapOrphans { pid, signal in
            _ = signals.send(pid, signal)
            errno = ESRCH
            return -1
        }
        #expect(killed.isEmpty)
        #expect(signals.calls.withLock { $0 } == [[-424_242, 0]])
        #expect(rig.recorded() == [])
    }

    @Test(.timeLimit(.minutes(1)))
    func aLedgerFromAnotherBootIsIgnoredAndEmptied() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.ledger(bootTime: { 1000 }).record([424_242])
        let signals = Signals()
        #expect(rig.ledger(bootTime: { 2000 }).reapOrphans(signal: signals.send).isEmpty)
        #expect(signals.calls.withLock { $0 }.isEmpty)
        #expect(rig.recorded() == [])
    }

    @Test func anUnknownBootTimeNeverReapsAndEmptiesTheFile() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.ledger(bootTime: { 0 }).record([424_242])
        let signals = Signals()
        // Stored 0 vs current 0, and stored real vs current 0, and stored 0 vs current real: all unknown.
        #expect(rig.ledger(bootTime: { 0 }).reapOrphans(signal: signals.send).isEmpty)
        #expect(rig.recorded() == [])
        rig.ledger(bootTime: { 5000 }).record([424_242])
        #expect(rig.ledger(bootTime: { 0 }).reapOrphans(signal: signals.send).isEmpty)
        rig.ledger(bootTime: { 0 }).record([424_242])
        #expect(rig.ledger(bootTime: { 5000 }).reapOrphans(signal: signals.send).isEmpty)
        #expect(signals.calls.withLock { $0 }.isEmpty)
        #expect(rig.recorded() == [])
    }

    @Test(.timeLimit(.minutes(1)))
    func killAllRewritesTheLedgerSoKilledGroupsAreNotListed() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let registry = ProcessGroupRegistry()
        registry.observe(rig.ledger())
        let process = try launchSleep(registry: registry, script: "exec sleep 60")
        #expect(rig.recorded() == [process.pid])
        #expect(registry.killAll() == [process.pid])
        #expect(rig.recorded() == [])
        #expect(await process.waitForExit() == .signaled(SIGKILL))
    }

    @Test func aCorruptFileIsEmptiedByReap() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try Data("{not json".utf8).write(to: rig.file)
        _ = rig.ledger().reapOrphans()
        #expect(rig.recorded() == [])
    }

    @Test func currentBootTimeIsInThePastAndStable() {
        let boot = ProcessGroupLedger.currentBootTime()
        #expect(boot > 0)
        #expect(boot <= Int(Date().timeIntervalSince1970))
        #expect(ProcessGroupLedger.currentBootTime() == boot)
    }

    @Test func aMissingFileIsEmpty() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let signals = Signals()
        #expect(rig.ledger().reapOrphans(signal: signals.send).isEmpty)
        #expect(signals.calls.withLock { $0 }.isEmpty)
    }

    @Test func aCorruptFileIsEmptyAndReplacedOnTheNextRecord() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try Data("{not json".utf8).write(to: rig.file)
        let signals = Signals()
        #expect(rig.ledger().reapOrphans(signal: signals.send).isEmpty)
        #expect(signals.calls.withLock { $0 }.isEmpty)
        rig.ledger().record([4242])
        #expect(rig.recorded() == [4242])
    }

    @Test func groupIDsOfOneOrLessAreNeverSignalled() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.ledger().record([-5, 0, 1, 777])
        let signals = Signals()
        let killed = rig.ledger().reapOrphans(signal: signals.send)
        #expect(killed == [777])
        #expect(signals.calls.withLock { $0 }.allSatisfy { $0[0] == -777 })
    }

    @Test(.timeLimit(.minutes(1)))
    func observeMirrorsTheRegistryOnRegisterAndUnregister() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let registry = ProcessGroupRegistry()
        registry.observe(rig.ledger())
        #expect(rig.recorded() == [])

        let first = try launchSleep(registry: registry, script: "exec sleep 60")
        #expect(Set(rig.recorded() ?? []) == registry.live)
        let second = try launchSleep(registry: registry, script: "exec sleep 60")
        #expect(Set(rig.recorded() ?? []) == [first.pid, second.pid])

        await first.terminate(grace: .seconds(5))
        // `terminate` returns after the group is marked gone, which unregisters under the lock.
        #expect(registry.live == [second.pid])
        #expect(Set(rig.recorded() ?? []) == [second.pid])

        registry.observe(nil)
        // register/unregister are synchronous, so a sentinel proves the detached ledger isn't written.
        registry.register(999_999)
        registry.unregister(999_999)
        await second.terminate(grace: .seconds(5))
        #expect(Set(rig.recorded() ?? []) == [second.pid], "a detached ledger isn't written")
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondLedgerOverTheSameFileReapsWhatACrashLeftBehind() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let registry = ProcessGroupRegistry()
        registry.observe(rig.ledger())
        let process = try launchSleep(registry: registry)
        let group = process.pid
        #expect(groupExists(group))

        // The daemon "crashes": a fresh ledger over the same file is what the next start sees.
        #expect(rig.ledger().reapOrphans() == [group])
        #expect(await process.waitForExit() == .signaled(SIGKILL))
        #expect(await groupEventuallyGone(group))
    }

    @Test(.timeLimit(.minutes(1)))
    func daemonStartReapsOrphansBeforeItObservesAndStopLeavesAnEmptyLedger() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()

        // The previous daemon's (private) registry left a live group in the ledger.
        let previous = ProcessGroupRegistry()
        previous.observe(ProcessGroupLedger(url: paths.processGroupsFile))
        let orphan = try launchSleep(registry: previous)
        let group = orphan.pid

        // Another test's group in a different registry is untouched: only the ledger's file decides.
        let bystanderRegistry = ProcessGroupRegistry()
        let bystander = try launchSleep(registry: bystanderRegistry)
        defer { bystanderRegistry.killAll() }

        let registry = ProcessGroupRegistry()
        let daemon = try await Daemon(paths: paths, version: "test", environment: { ["PATH": "/usr/bin:/bin"] }, terminalShell: nil, registry: registry, ledger: ProcessGroupLedger(url: paths.processGroupsFile))
        try await daemon.start()
        #expect(await orphan.waitForExit() == .signaled(SIGKILL))
        #expect(await groupEventuallyGone(group))
        #expect(groupExists(bystander.pid))
        let data = try Data(contentsOf: paths.processGroupsFile)
        #expect(try (JSONSerialization.jsonObject(with: data) as? [String: Any])?["groups"] as? [Int] == [])

        await daemon.stop()
        let after = try Data(contentsOf: paths.processGroupsFile)
        #expect(try (JSONSerialization.jsonObject(with: after) as? [String: Any])?["groups"] as? [Int] == [])
    }
}
