import ServiceManagement
import Testing
@testable import Percolator_Dev

@MainActor @Suite struct DaemonLauncherTests {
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

    actor TargetLog {
        private(set) var all: [String] = []
        func record(_ target: String) { all.append(target) }
    }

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
        await DaemonLauncher(service: service).restart()
        #expect(service.unregisterCalls == 1)
        #expect(service.registerCalls == 1)
        #expect(service.status == .enabled)
    }

    @Test func restartKicksTheJobSoItSpawnsAfterRegistering() async {
        let log = TargetLog()
        let launcher = DaemonLauncher(service: FakeService(.enabled), kickstarter: { await log.record($0); return 0 })
        await launcher.restart(uid: 501)
        #expect(await log.all == ["gui/501/\(DaemonIdentity.label)"])
    }

    @Test func restartDoesNotKickAJobThatNeedsApproval() async {
        let log = TargetLog()
        let service = FakeService(.enabled)
        service.statusAfterRegister = .requiresApproval
        let launcher = DaemonLauncher(service: service, kickstarter: { await log.record($0); return 0 })
        await launcher.restart(uid: 501)
        #expect(await log.all.isEmpty)
        #expect(launcher.state == .requiresApproval)
    }

    @Test func aFailedKickAfterRestartLeavesTheStateEnabled() async {
        let launcher = DaemonLauncher(service: FakeService(.enabled), kickstarter: { _ in 113 })
        await launcher.restart()
        #expect(launcher.state == .enabled)
    }

    @Test func kickstartUsesTheInjectedRunnerAndRegistersOnFailure() async {
        let service = FakeService(.notRegistered)
        let launcher = DaemonLauncher(service: service, kickstarter: { _ in 113 })
        await launcher.kickstart()
        #expect(service.registerCalls == 1)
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
        let launcher = DaemonLauncher(service: FakeService(.enabled))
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
