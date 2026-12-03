import ServiceManagement
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonLauncherTests {
    final class FakeService: ServiceRegistration {
        var status: SMAppService.Status
        var registerError: (any Error)?
        var statusAfterRegister: SMAppService.Status = .enabled
        var unregisterError: (any Error)?
        private(set) var registerCalls = 0
        private(set) var unregisterCalls = 0

        init(_ status: SMAppService.Status) { self.status = status }

        func register() throws {
            registerCalls += 1
            if let registerError { throw registerError }
            status = statusAfterRegister
        }

        func unregister() async throws {
            unregisterCalls += 1
            if let unregisterError { throw unregisterError }
            status = .notRegistered
        }
    }

    struct Boom: Error {}

    actor CallLog {
        private(set) var all: [[String]] = []
        func record(_ arguments: [String]) { all.append(arguments) }
    }

    /// Never a real `launchctl` from a test: a restart that reaches its kickstart would restart the real Debug daemon.
    static let noLaunchctl: @Sendable ([String]) async -> LaunchctlResult = { _ in 0 }

    /// The kickstart fails (job not loaded) but the job `print` then finds is loaded and neither running nor failing:
    /// registering was enough, nothing to repair.
    static let kickstartFailsUntilRegistered: @Sendable ([String]) async -> LaunchctlResult = { $0.first == "print" ? 0 : 113 }

    @Test func registersWhenNotRegistered() {
        let service = FakeService(.notRegistered)
        #expect(DaemonLauncher(service: service).ensureRegistered() == .enabled)
        #expect(service.registerCalls == 1)
    }

    @Test func leavesAnEnabledAgentAlone() {
        let service = FakeService(.enabled)
        #expect(DaemonLauncher(service: service).ensureRegistered() == .enabled)
        #expect(service.registerCalls == 0)
    }

    @Test func reportsThatApprovalIsNeededWithoutRegisteringAgain() {
        let service = FakeService(.requiresApproval)
        #expect(DaemonLauncher(service: service).ensureRegistered() == .requiresApproval)
        #expect(service.registerCalls == 0)
    }

    @Test func reportsAFailedRegistration() {
        let service = FakeService(.notRegistered)
        service.registerError = Boom()
        guard case .failed = DaemonLauncher(service: service).ensureRegistered() else {
            Issue.record("expected .failed")
            return
        }
    }

    @Test func restartUnregistersThenRegisters() async {
        let service = FakeService(.enabled)
        await DaemonLauncher(service: service, launchctl: Self.noLaunchctl).restart()
        #expect(service.unregisterCalls == 1)
        #expect(service.registerCalls == 1)
        #expect(service.status == .enabled)
    }

    @Test func restartKicksTheJobSoItSpawnsAfterRegistering() async {
        let log = CallLog()
        let launcher = DaemonLauncher(service: FakeService(.enabled), launchctl: { await log.record($0); return 0 })
        await launcher.restart(uid: 501)
        #expect(await log.all == [["kickstart", "-k", "gui/501/\(DaemonIdentity.label)"]])
    }

    @Test func restartDoesNotKickAJobThatNeedsApproval() async {
        let log = CallLog()
        let service = FakeService(.enabled)
        service.statusAfterRegister = .requiresApproval
        let launcher = DaemonLauncher(service: service, launchctl: { await log.record($0); return 0 })
        await launcher.restart(uid: 501)
        #expect(await log.all.isEmpty)
        #expect(launcher.state == .requiresApproval)
    }

    @Test func aFailedKickAfterRestartLeavesTheStateEnabled() async {
        let launcher = DaemonLauncher(service: FakeService(.enabled), launchctl: { _ in 113 })
        await launcher.restart()
        #expect(launcher.state == .enabled)
    }

    @Test func kickstartUsesTheInjectedRunnerAndRegistersOnFailure() async {
        let service = FakeService(.notRegistered)
        let launcher = DaemonLauncher(service: service, launchctl: Self.kickstartFailsUntilRegistered)
        await launcher.kickstart()
        #expect(service.registerCalls == 1)
    }

    @Test func startKickstartsWithoutKillingARunningDaemon() async {
        let log = CallLog()
        let launcher = DaemonLauncher(service: FakeService(.enabled), launchctl: { await log.record($0); return 0 })
        await launcher.start(uid: 501)
        #expect(await log.all == [["kickstart", "gui/501/\(DaemonIdentity.label)"], ["print", "gui/501/\(DaemonIdentity.label)"]])
        #expect(launcher.state == .enabled)
    }

    @Test func aFailedStartRegistersTheAgent() async {
        let service = FakeService(.notRegistered)
        let launcher = DaemonLauncher(service: service, launchctl: Self.kickstartFailsUntilRegistered)
        await launcher.start()
        #expect(service.registerCalls == 1)
        #expect(launcher.state == .enabled)
    }

    @Test func aFailedStartWhoseRegistrationFailsReportsIt() async {
        let service = FakeService(.notRegistered)
        service.registerError = Boom()
        let launcher = DaemonLauncher(service: service, launchctl: Self.kickstartFailsUntilRegistered)
        await launcher.start()
        guard case .failed? = launcher.state else {
            Issue.record("expected .failed, got \(String(describing: launcher.state))")
            return
        }
    }

    @Test func kickstartStillKillsAndRestarts() async {
        let log = CallLog()
        await DaemonLauncher(service: FakeService(.enabled), launchctl: { await log.record($0); return 0 }).kickstart(uid: 501)
        #expect(await log.all == [["kickstart", "-k", "gui/501/\(DaemonIdentity.label)"], ["print", "gui/501/\(DaemonIdentity.label)"]])
    }

    @Test func restartReportsAFailedUnregister() async {
        let service = FakeService(.enabled)
        service.unregisterError = Boom()
        let launcher = DaemonLauncher(service: service)
        await launcher.restart()
        guard case .failed? = launcher.state else {
            Issue.record("expected .failed, got \(String(describing: launcher.state))")
            return
        }
    }

    @Test func restartReportsAFailedRegister() async {
        let service = FakeService(.enabled)
        service.registerError = Boom()
        let launcher = DaemonLauncher(service: service)
        await launcher.restart()
        guard case .failed? = launcher.state else {
            Issue.record("expected .failed, got \(String(describing: launcher.state))")
            return
        }
    }

    @Test func restartRefreshesTheStateOnSuccess() async {
        let launcher = DaemonLauncher(service: FakeService(.enabled), launchctl: Self.noLaunchctl)
        await launcher.restart()
        #expect(launcher.state == .enabled)
    }

    @Test func refreshingAUserDisabledAgentNeverRegistersIt() {
        let service = FakeService(.notRegistered)
        let launcher = DaemonLauncher(service: service)
        launcher.refreshStatus()
        #expect(service.registerCalls == 0)
        guard case .failed? = launcher.state else {
            Issue.record("expected .failed, got \(String(describing: launcher.state))")
            return
        }
    }

    @Test func refreshingPicksUpApprovalWithoutRegistering() {
        let service = FakeService(.requiresApproval)
        let launcher = DaemonLauncher(service: service)
        launcher.refreshStatus()
        #expect(launcher.state == .requiresApproval)
        service.status = .enabled
        launcher.refreshStatus()
        #expect(launcher.state == .enabled)
        #expect(service.registerCalls == 0)
    }

    @Test func aMissingPlistIsReportedSpecificallyWhenRegisteringFails() {
        let service = FakeService(.notFound)
        service.registerError = Boom()
        let launcher = DaemonLauncher(service: service)
        _ = launcher.ensureRegistered()
        guard case .failed(let message)? = launcher.state else {
            Issue.record("expected .failed")
            return
        }
        #expect(message.contains("missing"))
        #expect(service.registerCalls == 1)
    }

    @Test func notFoundBeforeTheFirstRegistrationStillRegisters() {
        let service = FakeService(.notFound)
        #expect(DaemonLauncher(service: service).ensureRegistered() == .enabled)
        #expect(service.registerCalls == 1)
    }

    // MARK: Stale or missing job while the service reports enabled (#1242)

    /// A fake `launchctl` whose `print` answers from `job` (the job's state as launchd would print it); a kickstart -k
    /// after a re-registration makes the job `afterRepair`. Every call is logged.
    actor FakeLaunchd {
        enum Job { case missing, running, spawnFailing, stopped }
        private(set) var job: Job
        private let afterRepair: Job
        private(set) var calls: [[String]] = []

        init(_ job: Job, afterRepair: Job = .running) {
            self.job = job
            self.afterRepair = afterRepair
        }

        func run(_ arguments: [String]) -> LaunchctlResult {
            calls.append(arguments)
            switch arguments.first {
            case "print":
                switch job {
                case .missing: return LaunchctlResult(status: 113, output: "Could not find service")
                case .running: return LaunchctlResult(status: 0, output: "gui/501/x = {\n\tstate = running\n\tpid = 4242\n}")
                case .spawnFailing:
                    return LaunchctlResult(
                        status: 0, output: "gui/501/x = {\n\truns = 183\n\tlast exit code = 78: EX_CONFIG\n\tspawn type = daemon (3)\n}"
                    )
                case .stopped:
                    return LaunchctlResult(status: 0, output: "gui/501/x = {\n\tstate = not running\n\tlast exit code = 0\n}")
                }
            case "kickstart":
                if arguments.contains("-k"), unregistered { job = afterRepair }
                return job == .missing ? 113 : 0
            default:
                return 0
            }
        }

        private var unregistered = false
        func noteUnregistered() { unregistered = true }
        func set(_ job: Job) { self.job = job }

        var printCount: Int { calls.count { $0.first == "print" } }
    }

    /// A service whose unregister tells the fake launchd the job was replaced.
    final class RepairingService: ServiceRegistration {
        let inner = FakeService(.enabled)
        let launchd: FakeLaunchd
        init(_ launchd: FakeLaunchd) { self.launchd = launchd }
        var status: SMAppService.Status { inner.status }
        func register() throws { try inner.register() }
        func unregister() async throws {
            try await inner.unregister()
            await launchd.noteUnregistered()
        }
    }

    private func launcher(_ launchd: FakeLaunchd, service: RepairingService? = nil) -> (DaemonLauncher, RepairingService) {
        let service = service ?? RepairingService(launchd)
        return (DaemonLauncher(service: service, launchctl: { await launchd.run($0) }), service)
    }

    @Test func anEnabledServiceWhoseJobIsNotLoadedIsRepairedOnce() async {
        let launchd = FakeLaunchd(.missing)
        let (launcher, service) = launcher(launchd)
        _ = launcher.ensureRegistered()
        await launcher.start(uid: 501)
        #expect(service.inner.unregisterCalls == 1)
        #expect(service.inner.registerCalls == 1)
        #expect(await launchd.calls.contains(["kickstart", "-k", "gui/501/\(DaemonIdentity.label)"]))
        #expect(await launchd.job == .running)
        #expect(launcher.state == .enabled)
    }

    @Test func anEnabledServiceWhoseJobKeepsFailingToSpawnIsRepaired() async {
        let launchd = FakeLaunchd(.spawnFailing)
        let (launcher, service) = launcher(launchd)
        _ = launcher.ensureRegistered()
        await launcher.start(uid: 501)
        #expect(service.inner.unregisterCalls == 1)
        #expect(service.inner.registerCalls == 1)
        #expect(launcher.state == .enabled)
    }

    @Test func aKickstartWhoseJobIsNotLoadedIsRepairedToo() async {
        let launchd = FakeLaunchd(.missing)
        let (launcher, service) = launcher(launchd)
        await launcher.kickstart(uid: 501)
        #expect(service.inner.unregisterCalls == 1)
        #expect(launcher.state == .enabled)
    }

    @Test func aRunningJobIsNeverUnregistered() async {
        let launchd = FakeLaunchd(.running)
        let (launcher, service) = launcher(launchd)
        _ = launcher.ensureRegistered()
        await launcher.start(uid: 501)
        await launcher.kickstart(uid: 501)
        #expect(service.inner.unregisterCalls == 0)
        #expect(service.inner.registerCalls == 0)
        #expect(launcher.state == .enabled)
    }

    /// A daemon the menu bar's Quit Daemon stopped: loaded, not running, exited cleanly. Not broken.
    @Test func aStoppedJobThatExitedCleanlyIsNotRepaired() async {
        let launchd = FakeLaunchd(.stopped)
        let (launcher, service) = launcher(launchd)
        await launcher.start(uid: 501)
        #expect(service.inner.unregisterCalls == 0)
    }

    @Test func aRepairThatLeavesTheJobBrokenFailsWithoutLooping() async {
        let launchd = FakeLaunchd(.spawnFailing, afterRepair: .spawnFailing)
        let (launcher, service) = launcher(launchd)
        _ = launcher.ensureRegistered()
        await launcher.start(uid: 501)
        #expect(launcher.state == .repairFailed)
        // Asking again in the same attempt never repairs again, and keeps the failure.
        await launcher.start(uid: 501)
        await launcher.kickstart(uid: 501)
        launcher.refreshStatus()
        #expect(service.inner.unregisterCalls == 1)
        #expect(launcher.state == .repairFailed)
    }

    @Test func aRepairWhoseUnregisterThrowsReportsIt() async {
        let launchd = FakeLaunchd(.missing)
        let service = RepairingService(launchd)
        service.inner.unregisterError = Boom()
        let (launcher, _) = launcher(launchd, service: service)
        await launcher.start(uid: 501)
        guard case .failed? = launcher.state else {
            Issue.record("expected .failed, got \(String(describing: launcher.state))")
            return
        }
        await launcher.start(uid: 501)
        #expect(service.inner.unregisterCalls == 1)
        guard case .failed? = launcher.state else {
            Issue.record("the failure should stay, got \(String(describing: launcher.state))")
            return
        }
    }

    /// The person turned Percolator off and on in Login Items after a failed repair: the next look clears the failure.
    @Test func aJobThatRecoversClearsTheRepairFailure() async {
        let launchd = FakeLaunchd(.spawnFailing, afterRepair: .spawnFailing)
        let (launcher, _) = launcher(launchd)
        await launcher.start(uid: 501)
        #expect(launcher.state == .repairFailed)
        await launchd.set(.running)
        await launcher.start(uid: 501)
        #expect(launcher.state == .enabled)
    }

    @Test func aConnectedDaemonClearsTheRepairFailure() async {
        let launchd = FakeLaunchd(.spawnFailing, afterRepair: .spawnFailing)
        let (launcher, _) = launcher(launchd)
        await launcher.start(uid: 501)
        #expect(launcher.state == .repairFailed)
        launcher.daemonConnected()
        #expect(launcher.state == .enabled)
    }

    @Test func aNewAttemptMayRepairAgain() async {
        let launchd = FakeLaunchd(.spawnFailing, afterRepair: .spawnFailing)
        let (launcher, service) = launcher(launchd)
        await launcher.start(uid: 501)
        #expect(launcher.state == .repairFailed)
        launcher.allowRepair()
        await launcher.start(uid: 501)
        #expect(service.inner.unregisterCalls == 2)
    }

    @Test func aRepairThatNeedsApprovalReportsApproval() async {
        let launchd = FakeLaunchd(.missing)
        let service = RepairingService(launchd)
        service.inner.statusAfterRegister = .requiresApproval
        let (launcher, _) = launcher(launchd, service: service)
        await launcher.start(uid: 501)
        #expect(launcher.state == .requiresApproval)
        #expect(await !launchd.calls.contains(["kickstart", "-k", "gui/501/\(DaemonIdentity.label)"]))
    }

    @Test func jobHealthReadsLaunchctlPrint() {
        #expect(DaemonLauncher.health(LaunchctlResult(status: 113, output: "")) == .notLoaded)
        #expect(DaemonLauncher.health(LaunchctlResult(status: 0, output: "\tstate = running\n\tpid = 12\n")) == .running)
        #expect(DaemonLauncher.health(LaunchctlResult(status: 0, output: "\tlast exit code = 78: EX_CONFIG\n")) == .spawnFailing)
        #expect(DaemonLauncher.health(LaunchctlResult(status: 0, output: "\tstate = spawn failed\n")) == .spawnFailing)
        #expect(DaemonLauncher.health(LaunchctlResult(status: 0, output: "\tstate = not running\n\tlast exit code = 0\n")) == .other)
        // A running daemon whose previous run failed is running.
        #expect(DaemonLauncher.health(LaunchctlResult(status: 0, output: "\tpid = 9\n\tlast exit code = 78: EX_CONFIG\n")) == .running)
        // A nested dictionary's pid or exit code is not the job's.
        #expect(DaemonLauncher.health(LaunchctlResult(status: 0, output: "\tendpoints = {\n\t\tpid = 3\n\t}\n")) == .other)
        #expect(DaemonLauncher.health(LaunchctlResult(status: 0, output: "\tlast exit code = 780\n")) == .other)
    }

    @Test func aPlistThatStaysNotFoundAfterRegisteringIsReportedAsMissing() {
        let service = FakeService(.notFound)
        service.statusAfterRegister = .notFound
        let launcher = DaemonLauncher(service: service)
        guard case .failed(let message) = launcher.ensureRegistered() else {
            Issue.record("expected .failed")
            return
        }
        #expect(message.contains("missing"))
    }
}
