import Darwin
import Foundation
import Synchronization
import Testing
import PercolatorProtocol
import PercolatorStore
@testable import PercolatorCore

/// `start` racing `stop` (a signal during a slow start): once `stop` has begun, `start` installs nothing (ledger observer,
/// heartbeat, sweeps) and runs no further step. (A late `stop` in the failed-start path would clean up at the end, but
/// only after timers ran past the stop and restore work ran on a stopped daemon.)
@Suite(.timeLimit(.minutes(1))) struct DaemonStartStopTests {
    private struct Rig {
        let temp: TempDir
        let paths: PercolatorPaths
        let registry: ProcessGroupRegistry
        let daemon: Daemon

        static func make() async throws -> Rig {
            let temp = try TempDir()
            let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            let registry = ProcessGroupRegistry()
            let daemon = try await Daemon(
                paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: registry,
                ledger: ProcessGroupLedger(url: paths.processGroupsFile), heartbeatInterval: .milliseconds(20), lowSpaceMonitor: true
            )
            return Rig(temp: temp, paths: paths, registry: registry, daemon: daemon)
        }
    }

    /// What `start` reached and what was installed at each step.
    private struct Reached: Equatable {
        var step: Daemon.StartStep
        var observed: Bool
        var timers: [String]
    }

    private final class Recorder: Sendable {
        private let reached = Mutex<[Reached]>([])
        var steps: [Reached] { reached.withLock { $0 } }
        func append(_ step: Reached) { reached.withLock { $0.append(step) } }
    }

    /// Records every start step; at `stopAt` it stops the daemon (the signal landing mid-start).
    private func record(_ rig: Rig, stopAt: Daemon.StartStep?) -> Recorder {
        let recorder = Recorder()
        let daemon = rig.daemon, registry = rig.registry
        daemon.setStartHookForTesting { step in
            recorder.append(Reached(step: step, observed: registry.isObservedForTesting, timers: daemon.timersForTesting))
            if step == stopAt { await daemon.stop() }
        }
        return recorder
    }

    private func isStopped(_ error: (any Error)?) -> Bool { error as? DaemonError == .stopped }

    /// What an unstopped `start` has installed on reaching each step, in order: the observer and the heartbeat and
    /// conversation sweep before the restore, the attachment and worktree pool sweeps after it.
    private static let installed: [Reached] = [
        Reached(step: .beforeObserve, observed: false, timers: []),
        Reached(step: .beforeAttachmentSweep, observed: true, timers: ["heartbeat", "conversationSweep"]),
        Reached(step: .beforeServe, observed: true, timers: ["heartbeat", "conversationSweep", "attachmentSweep", "worktreePoolSweep", "lowSpaceMonitor", "simulatorIdleMonitor", "simulatorImport"]),
        Reached(step: .afterServe, observed: true, timers: ["heartbeat", "conversationSweep", "attachmentSweep", "worktreePoolSweep", "lowSpaceMonitor", "simulatorIdleMonitor", "simulatorImport"])
    ]

    /// The steps up to and including `step`, each with what was installed on reaching it.
    private static func installed(through step: Daemon.StartStep) -> [Reached] {
        let end = installed.firstIndex { $0.step == step }!
        return Array(installed[...end])
    }

    @Test(.timeLimit(.minutes(1)))
    func aFullStartReachesEveryStepInstallingInOrder() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        let reached = record(rig, stopAt: nil)
        defer { rig.daemon.setStartHookForTesting(nil) }
        try await rig.daemon.start()
        #expect(reached.steps == Self.installed)
        await rig.daemon.stop()
    }

    /// #894: a debug daemon asked for the sample sidebar has it before the first client, running states included (the
    /// startup reconcile ran first), and puts its sample folders under its own home.
    @Test(.timeLimit(.minutes(1)))
    func aDemoStartSeedsTheSampleSidebarAfterTheReconcile() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        rig.daemon.seedDemoSidebarForTesting()
        try await rig.daemon.start()
        let store = await rig.daemon.manager.store
        let projects = await store.projects
        #expect(!projects.isEmpty)
        #expect(projects.allSatisfy { $0.path.hasPrefix(rig.paths.root.path) })
        var sessions: [Session] = []
        for project in projects { sessions += await store.sessions(in: project.id) }
        #expect(sessions.contains { $0.status == .running } && sessions.contains { $0.status == .waiting })
        await rig.daemon.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func startAfterStopThrowsAndRunsNothing() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        let reached = record(rig, stopAt: nil)
        defer { rig.daemon.setStartHookForTesting(nil) }
        await rig.daemon.stop()
        var failure: (any Error)?
        do { try await rig.daemon.start() } catch { failure = error }
        #expect(isStopped(failure))
        #expect(reached.steps.isEmpty, "no start step ran after the stop")
        #expect(!rig.registry.isObservedForTesting)
        #expect(rig.daemon.timersForTesting.isEmpty)
        await rig.daemon.stop()
    }

    /// #1149: a test daemon never reads the real disk's free space (a low disk would publish `disk.lowSpaceState` and trash
    /// its slots); only the executable turns the monitor on.
    @Test(.timeLimit(.minutes(1)))
    func aTestDaemonRunsNoLowSpaceMonitorByDefault() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let daemon = try await Daemon(
            paths: PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory)), version: "test",
            environment: StubClaude.environment
        )
        try await daemon.start()
        #expect(!daemon.timersForTesting.contains("lowSpaceMonitor"))
        #expect(daemon.timersForTesting.contains("worktreePoolSweep"), "the other timers still run")
        await daemon.stop()
    }

    /// #1515: the stop closes the database before it gives the home up. Left to the daemon's deallocation, the close
    /// (and its exclusive lock) ran while the next daemon on the home was opening the file.
    @Test(.timeLimit(.minutes(1)))
    func aStopClosesTheDatabaseWhileTheDaemonIsStillHeld() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try await rig.daemon.start()
        let database = try #require(await rig.daemon.manager.store.database)
        #expect(throws: Never.self) { try database.read { try $0.projects() } }
        await rig.daemon.stop()
        #expect(throws: (any Error).self, "closed") { try database.read { try $0.projects() } }
    }

    @Test(.timeLimit(.minutes(1)))
    func stopTwiceIsSafe() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try await rig.daemon.start()
        #expect(rig.registry.isObservedForTesting)
        #expect(rig.daemon.timersForTesting == ["heartbeat", "conversationSweep", "attachmentSweep", "worktreePoolSweep", "lowSpaceMonitor", "simulatorIdleMonitor", "simulatorImport"])
        await rig.daemon.stop()
        await rig.daemon.stop()
        #expect(!rig.registry.isObservedForTesting)
        #expect(rig.daemon.timersForTesting.isEmpty)
        // The lock is free: another daemon over the same home starts.
        let again = try await Daemon(
            paths: rig.paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry()
        )
        try await again.start()
        await again.stop()
    }

    /// `.afterServe`: the stop lands once the server listens; start must not go on to the system refresh, the remote
    /// listener or the launch probes (all shut down by that stop).
    @Test(.timeLimit(.minutes(1)), arguments: [Daemon.StartStep.beforeObserve, .beforeAttachmentSweep, .beforeServe, .afterServe])
    func aStopLandingMidStartLeavesNothingRunning(step: Daemon.StartStep) async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        let reached = record(rig, stopAt: step)
        defer { rig.daemon.setStartHookForTesting(nil) }
        var failure: (any Error)?
        do { try await rig.daemon.start() } catch { failure = error }
        #expect(isStopped(failure))
        // Every step up to the stop ran (with what it installed), and none after it.
        #expect(reached.steps == Self.installed(through: step), "no start step ran after the stop")
        #expect(!rig.registry.isObservedForTesting)
        #expect(rig.daemon.timersForTesting.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.paths.socket.path), "nothing is served")
        await rig.daemon.stop()
    }

    /// The failed-start path still stops everything, and the caller sees the original error.
    @Test(.timeLimit(.minutes(1)))
    func aFailedStartStopsAndKeepsItsError() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        // An immutable file where the socket goes: the bind fails late in `start`. The flag is cleared before the file is
        // made (a stale one from an earlier crashed run) and in a defer registered first, so the temp dir always deletes.
        let socket = rig.paths.socket.path
        _ = chflags(socket, 0)
        defer { _ = chflags(socket, 0) }
        try Data().write(to: rig.paths.socket)
        #expect(chflags(socket, UInt32(UF_IMMUTABLE)) == 0)
        var failure: (any Error)?
        do { try await rig.daemon.start() } catch { failure = error }
        #expect(failure != nil)
        #expect(!isStopped(failure), "the bind error, not `DaemonError.stopped`")
        #expect(!rig.registry.isObservedForTesting)
        #expect(rig.daemon.timersForTesting.isEmpty)
        // A start after the failed one is refused: the failed start stopped the daemon.
        var again: (any Error)?
        do { try await rig.daemon.start() } catch { again = error }
        #expect(isStopped(again))
    }
}
