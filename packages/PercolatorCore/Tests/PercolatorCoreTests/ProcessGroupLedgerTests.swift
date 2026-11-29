import Darwin
import Foundation
import Synchronization
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ProcessGroupLedgerTests {
    private struct Rig {
        let temp: TempDir
        var file: URL { temp.url.appending(path: "process-groups.json") }
        init() throws { temp = try TempDir() }
        func ledger(
            bootTime: @escaping @Sendable () -> Int = ProcessGroupLedger.currentBootTime,
            startTime: @escaping @Sendable (pid_t) -> (sec: Int, usec: Int)? = ProcessGroupLedger.processStartTime
        ) -> ProcessGroupLedger {
            // No members: the tests' made-up pgids may name real groups on this Mac (#1086). The leaderless sweep
            // itself is `ProcessGroupSweepTests`.
            ProcessGroupLedger(
                url: file, bootTime: bootTime, startTime: startTime,
                groupMembers: { _ in [] }, sessionMembers: { _ in [] }
            )
        }
        /// The entries on disk, or nil when the file is missing or unreadable.
        func entries() -> [[String: Any]]? {
            guard let data = try? Data(contentsOf: file),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return object["entries"] as? [[String: Any]]
        }
        /// The group ids on disk, or nil when the file is missing or unreadable.
        func recorded() -> [Int32]? {
            entries()?.compactMap { ($0["pgid"] as? Int).map { Int32($0) } }
        }
        func writeRaw(_ json: String) throws { try Data(json.utf8).write(to: file) }
    }

    /// A leader plus a child in its group. Killed members linger as zombies until reaped, so a group is only
    /// observably gone a moment after the leader is.
    private func launchSleep(registry: ProcessGroupRegistry, script: String = "sleep 60 & sleep 60") throws -> ManagedProcess {
        try ManagedProcess.launch(ProcessConfiguration(
            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"],
            currentDirectory: URL(fileURLWithPath: "/")
        ), registry: registry)
    }

    /// `launchSleep` once both children exist: a fork racing the group SIGKILL would escape it and keep the group alive for its full 60 s.
    private func launchGroup(registry: ProcessGroupRegistry, in directory: URL) async throws -> ManagedProcess {
        let ready = directory.appending(path: "ready-\(UUID().uuidString)")
        let process = try launchSleep(registry: registry, script: "sleep 60 & sleep 60 & : > '\(ready.path)'; wait")
        #expect(await TerminalProbe.eventually { FileManager.default.fileExists(atPath: ready.path) })
        return process
    }

    private func groupExists(_ group: pid_t) -> Bool {
        kill(-group, 0) == 0
    }

    private func groupEventuallyGone(_ group: pid_t) async -> Bool {
        await TerminalProbe.eventually { kill(-group, 0) == -1 && errno == ESRCH }
    }

    /// Records every call and answers like a live group (so a SIGKILL "succeeds").
    /// With `processExists` false a probe of the bare pid answers ESRCH (the leader is dead); groups always answer like live ones.
    private final class Signals: Sendable {
        let calls = Mutex<[[Int32]]>([])
        let processExists: Bool
        init(processExists: Bool = true) { self.processExists = processExists }
        func send(_ pid: pid_t, _ signal: Int32) -> Int32 {
            calls.withLock { $0.append([pid, signal]) }
            if pid > 0, !processExists {
                errno = ESRCH
                return -1
            }
            return 0
        }
    }

    private static let started: @Sendable (pid_t) -> (sec: Int, usec: Int)? = { _ in (1000, 5) }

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
        rig.ledger(startTime: Self.started).record([424_242])
        let signals = Signals()
        let killed = rig.ledger(startTime: Self.started).reapOrphans { pid, signal in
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
        rig.ledger(bootTime: { 1000 }, startTime: Self.started).record([424_242])
        let signals = Signals()
        #expect(rig.ledger(bootTime: { 2000 }).reapOrphans(signal: signals.send).isEmpty)
        #expect(signals.calls.withLock { $0 }.isEmpty)
        #expect(rig.recorded() == [])
    }

    @Test func anUnknownBootTimeNeverReapsAndEmptiesTheFile() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.ledger(bootTime: { 0 }, startTime: Self.started).record([424_242])
        let signals = Signals()
        // Stored 0 vs current 0, and stored real vs current 0, and stored 0 vs current real: all unknown.
        #expect(rig.ledger(bootTime: { 0 }).reapOrphans(signal: signals.send).isEmpty)
        #expect(rig.recorded() == [])
        rig.ledger(bootTime: { 5000 }, startTime: Self.started).record([424_242])
        #expect(rig.ledger(bootTime: { 0 }).reapOrphans(signal: signals.send).isEmpty)
        rig.ledger(bootTime: { 0 }, startTime: Self.started).record([424_242])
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
        // Unreadable by construction: the real lookup reads pid 4242, which a busy machine may be running (#465).
        rig.ledger(startTime: { _ in nil }).record([4242])
        #expect(rig.recorded() == [4242])
        #expect(rig.entries()?.first?["startSec"] == nil, "an unreadable start time is recorded as unknown")
    }

    @Test func groupIDsOfOneOrLessAreNeverSignalled() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.ledger(startTime: Self.started).record([-5, 0, 1, 777])
        let signals = Signals()
        let killed = rig.ledger(startTime: Self.started).reapOrphans(signal: signals.send)
        #expect(killed == [777])
        #expect(signals.calls.withLock { $0 }.allSatisfy { abs($0[0]) == 777 })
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
        let process = try await launchGroup(registry: registry, in: rig.temp.url)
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
        let orphan = try await launchGroup(registry: previous, in: temp.url)
        let group = orphan.pid
        // The ledger now holds the group; detach it so the Daemon's ledger is the only writer to the file.
        previous.observe(nil)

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
        #expect(try (JSONSerialization.jsonObject(with: data) as? [String: Any])?["entries"] as? [Int] == [])

        await daemon.stop()
        let after = try Data(contentsOf: paths.processGroupsFile)
        #expect(try (JSONSerialization.jsonObject(with: after) as? [String: Any])?["entries"] as? [Int] == [])
    }

    @Test func aReusedPidIsNeverKilled() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.ledger(startTime: { _ in (1000, 5) }).record([777])
        let signals = Signals()
        // Pid 777 is now an unrelated process that started later.
        let killed = rig.ledger(startTime: { _ in (9999, 1) }).reapOrphans(signal: signals.send)
        #expect(killed.isEmpty)
        #expect(signals.calls.withLock { $0 }.isEmpty)
        #expect(rig.recorded() == [])
    }

    @Test func aDifferentStartMicrosecondIsAReusedPid() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.ledger(startTime: { _ in (1000, 5) }).record([777])
        let signals = Signals()
        #expect(rig.ledger(startTime: { _ in (1000, 6) }).reapOrphans(signal: signals.send).isEmpty)
        #expect(signals.calls.withLock { $0 }.isEmpty)
    }

    /// The id of a live group this host really runs, so a ledger that reads the host's process table finds members (#1089).
    private func liveHostGroup(_ registry: ProcessGroupRegistry, in directory: URL) async throws -> pid_t {
        try await launchGroup(registry: registry, in: directory).pid
    }

    @Test(.timeLimit(.minutes(1)))
    func aLeaderlessGroupIsNeverKilled() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let host = ProcessGroupRegistry()
        defer { host.killAll() }
        let group = try await liveHostGroup(host, in: rig.temp.url)
        rig.ledger(startTime: Self.started).record([group])
        let signals = Signals(processExists: false)
        // The leader is gone and the injected lookup lists no members: nothing is signalled, whatever the host runs.
        #expect(rig.ledger(startTime: { _ in nil }).reapOrphans(signal: signals.send).isEmpty)
        #expect(signals.calls.withLock { $0 }.isEmpty)
        #expect(rig.recorded() == [])
    }

    @Test(.timeLimit(.minutes(1)))
    func aLeaderThatExistsButCannotBeReadIsLeftAlone() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let host = ProcessGroupRegistry()
        defer { host.killAll() }
        let group = try await liveHostGroup(host, in: rig.temp.url)
        rig.ledger(startTime: Self.started).record([group])
        let signals = Signals(processExists: true)
        #expect(rig.ledger(startTime: { _ in nil }).reapOrphans(signal: signals.send).isEmpty)
        #expect(signals.calls.withLock { $0 }.isEmpty)
    }

    @Test func theSameStartTimeIsKilled() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.ledger(startTime: { _ in (1000, 5) }).record([777])
        let signals = Signals()
        #expect(rig.ledger(startTime: { _ in (1000, 5) }).reapOrphans(signal: signals.send) == [777])
        #expect(signals.calls.withLock { $0 } == [[-777, 0], [-777, SIGKILL]])
    }

    @Test func anEntryWithoutAStartTimeIsNeverReaped() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.ledger(startTime: { _ in nil }).record([777])
        let signals = Signals()
        #expect(rig.ledger(startTime: Self.started).reapOrphans(signal: signals.send).isEmpty)
        #expect(signals.calls.withLock { $0 }.isEmpty)
        #expect(rig.recorded() == [])
    }

    @Test func anOldShapeFileReapsNothingAndIsEmptied() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let boot = ProcessGroupLedger.currentBootTime()
        try rig.writeRaw(#"{"bootTime": \#(boot), "groups": [777, 778]}"#)
        let signals = Signals()
        #expect(rig.ledger(startTime: Self.started).reapOrphans(signal: signals.send).isEmpty)
        #expect(signals.calls.withLock { $0 }.isEmpty)
        #expect(rig.recorded() == [])
    }

    @Test func theStartTimeIsCapturedOnFirstRecordNotRefreshed() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let calls = Mutex(0)
        // The leader dies after the first record; later records must keep the start time captured while it lived.
        let ledger = rig.ledger(startTime: { _ in
            calls.withLock { $0 += 1 }
            return calls.withLock { $0 } == 1 ? (1000, 5) : nil
        })
        ledger.record([777])
        ledger.record([777, 778])
        #expect(rig.entries()?.first?["startSec"] as? Int == 1000)
        #expect(rig.entries()?.first?["startUsec"] as? Int == 5)
    }

    @Test func theRealStartTimeOfThisProcessIsReadableAndAnUnusedPidIsNot() {
        let mine = ProcessGroupLedger.processStartTime(getpid())
        #expect(mine != nil)
        #expect(ProcessGroupLedger.processStartTime(getpid()).map { [$0.sec, $0.usec] } == mine.map { [$0.sec, $0.usec] })
        #expect(ProcessGroupLedger.processStartTime(Int32.max) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func stopWithGroupsStillLiveKeepsTheLedger() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let registry = ProcessGroupRegistry()
        let daemon = try await Daemon(paths: paths, version: "test", environment: { ["PATH": "/usr/bin:/bin"] }, terminalShell: nil, registry: registry, ledger: ProcessGroupLedger(url: paths.processGroupsFile))
        try await daemon.start()
        // A group the daemon couldn't stop (it isn't an agent or terminal of this daemon) is still registered at stop.
        let stubborn = try launchSleep(registry: registry, script: "exec sleep 60")
        defer { registry.killAll() }
        await daemon.stop()
        let data = try Data(contentsOf: paths.processGroupsFile)
        let entries = try #require((JSONSerialization.jsonObject(with: data) as? [String: Any])?["entries"] as? [[String: Any]])
        #expect(entries.compactMap { $0["pgid"] as? Int } == [Int(stubborn.pid)])
        #expect(entries.first?["startSec"] is Int)
    }
}
