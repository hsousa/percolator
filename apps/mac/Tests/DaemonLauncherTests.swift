import ServiceManagement
import Testing
@testable import Percolator_Dev

@MainActor @Suite struct DaemonLauncherTests {
    final class FakeService: ServiceRegistration {
        var status: SMAppService.Status
        var registerError: (any Error)?
        private(set) var registerCalls = 0
        private(set) var unregisterCalls = 0

        init(_ status: SMAppService.Status) { self.status = status }

        func register() throws {
            registerCalls += 1
            if let registerError { throw registerError }
            status = .enabled
        }

        func unregister() async throws {
            unregisterCalls += 1
            status = .notRegistered
        }
    }

    struct Boom: Error {}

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
}
