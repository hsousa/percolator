import Foundation
import PercolatorProtocol
import PercolatorClient
import Testing
@testable import Percolator_Dev

@MainActor @Suite struct AppModelTests {
    static let id = SessionID(host: HostID(rawValue: "h"), local: "s")

    @Test func aRequestedSelectionIsTakenExactlyOnce() {
        let model = AppModel()
        model.requestSelection(Self.id)
        #expect(model.takePendingSelection() == Self.id)
        #expect(model.takePendingSelection() == nil)
    }

    @Test func aNewRequestReplacesAnUntakenOne() {
        let model = AppModel()
        let other = SessionID(host: HostID(rawValue: "h"), local: "t")
        model.requestSelection(Self.id)
        model.requestSelection(other)
        #expect(model.takePendingSelection() == other)
    }

    @Test func aWindowShowingASessionCountsAsViewingItOnlyWhileItIsReported() {
        let model = AppModel()
        let window = UUID()
        #expect(!model.isViewing(Self.id))
        model.setViewing(window, Self.id)
        #expect(model.viewingSessions == [Self.id])
        model.setViewing(window, nil)
        #expect(model.viewingSessions.isEmpty)
    }

    struct NeverConnects: DaemonConnecting {
        func connect() async throws -> any DaemonLink { throw ClientError.connectionClosed }
    }

    private func normalLaunch() -> LaunchOptions { LaunchOptions(arguments: ["Percolator"], environment: [:]) }

    @Test func startRegistersAndConnectsOncePerLaunchNoMatterHowManyWindowsAsk() async {
        let service = DaemonLauncherTests.FakeService(.notRegistered)
        let model = AppModel(options: normalLaunch(), service: service, connector: NeverConnects())
        model.start()
        model.start()
        #expect(model.hasStarted)
        #expect(service.registerCalls == 1)
        await model.store.stop()
    }

    /// Before any window starts the model: a notification click that launched the app needs the delegate already set.
    @Test func theNotificationDelegateIsInstalledAtLaunchOutsideTests() {
        let service = DaemonLauncherTests.FakeService(.enabled)
        let model = AppModel(options: normalLaunch(), service: service, connector: NeverConnects())
        #expect(model.systemNotifications != nil)
        #expect(!model.hasStarted)
        #if DEBUG
        let options = LaunchOptions(arguments: ["Percolator", "-UITesting"], environment: [:])
        let uiTest = AppModel(options: options, connector: NeverConnects())
        #expect(uiTest.systemNotifications == nil)
        #endif
    }

    @Test func aHostedUnitTestRunNeverStartsTheStoreOrTheLauncher() {
        let options = LaunchOptions(arguments: ["Percolator"], environment: ["XCTestConfigurationFilePath": "/x"])
        let service = DaemonLauncherTests.FakeService(.notRegistered)
        let model = AppModel(options: options, service: service, connector: NeverConnects())
        model.start()
        #if DEBUG
        #expect(!model.hasStarted)
        #expect(model.launcher == nil)
        #endif
        #expect(service.registerCalls == 0)
    }

    @Test func replacingTheDaemonRestartsTheAgent() async {
        let service = DaemonLauncherTests.FakeService(.enabled)
        let model = AppModel(options: normalLaunch(), service: service, connector: NeverConnects())
        await model.replaceDaemon()
        #expect(service.unregisterCalls == 1)
        #expect(service.registerCalls == 1)
    }

    @Test func registeredDefaultsKeepWindowsOnQuit() {
        #expect(PercolatorApp.registeredDefaults["NSQuitAlwaysKeepsWindows"] as? Bool == true)
    }
}
