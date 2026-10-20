import Foundation
import PercolatorProtocol
import PercolatorClient
import Testing
@testable import Percolator_Dev

@MainActor @Suite struct AppModelTests {
    static let id = SessionID(host: HostID(rawValue: "h"), local: "s")

    static let here = HostSession(host: .local, session: id)

    @Test func aRequestedSelectionIsTakenExactlyOnce() {
        let model = AppModel()
        model.requestSelection(host: .local, session: Self.id)
        #expect(model.takePendingSelection() == Self.here)
        #expect(model.takePendingSelection() == nil)
    }

    @Test func aNewRequestReplacesAnUntakenOne() {
        let model = AppModel()
        let other = SessionID(host: HostID(rawValue: "h"), local: "t")
        model.requestSelection(host: .local, session: Self.id)
        model.requestSelection(host: .local, session: other)
        #expect(model.takePendingSelection() == HostSession(host: .local, session: other))
    }

    @Test func aWindowShowingASessionCountsAsViewingItOnlyWhileItIsReported() {
        let model = AppModel()
        let window = UUID()
        #expect(!model.isViewing(host: .local, session: Self.id))
        model.setViewing(window, Self.here)
        #expect(model.viewingSessions == [Self.here])
        #expect(model.isViewing(host: .local, session: Self.id))
        model.setViewing(window, nil)
        #expect(model.viewingSessions.isEmpty)
    }

    // MARK: Host-aware selection and notifications (#158)

    @Test func aPendingSelectionCarriesItsRemoteHost() throws {
        let hosts = HostScopeFixtures.hosts()
        let remote = try hosts.addHost(name: "Studio", url: HostScopeFixtures.url("studio"))
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts)
        model.requestSelection(host: remote.ref, session: Self.id)
        #expect(model.takePendingSelection() == HostSession(host: remote.ref, session: Self.id))
    }

    @Test func aPendingSelectionForARemovedOrUnknownHostIsDropped() async throws {
        let hosts = HostScopeFixtures.hosts()
        let remote = try hosts.addHost(name: "Studio", url: HostScopeFixtures.url("studio"))
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts)
        model.requestSelection(host: remote.ref, session: Self.id)
        try await hosts.removeHost(remote.remote!.id)
        #expect(model.takePendingSelection() == nil)
        model.requestSelection(host: .remote("h-nope"), session: Self.id)
        #expect(model.takePendingSelection() == nil)
    }

    @Test func clickingANotificationOfAnUnknownHostOnlyBringsTheAppForward() {
        let model = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts())
        let brought = Counter()
        model.bringForward = { brought.value += 1 }
        model.showSession(host: .remote("h-gone"), session: Self.id)
        #expect(brought.value == 1)
        #expect(model.takePendingSelection() == nil)
        model.showSession(host: .local, session: Self.id)
        #expect(brought.value == 2)
        #expect(model.takePendingSelection() == Self.here)
    }

    @MainActor final class Counter { var value = 0 }

    /// Two hosts reporting the same SessionID (HostIDs aren't unique across Macs): viewing it on one host neither
    /// suppresses the other's notification nor marks the other's session seen.
    @Test func viewingASessionOnOneHostLeavesTheSameIDOnAnotherHostAlone() async throws {
        let hosts = HostScopeFixtures.hosts()
        let remote = try hosts.addHost(name: "Studio", url: HostScopeFixtures.url("studio"))
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts)
        let remoteScope = try #require(model.scope(for: remote.ref))
        let center = FakeCenter()
        model.local.notifications.useCenter(center)
        remoteScope.notifications.useCenter(center)

        model.setViewing(UUID(), Self.here)
        let running = NotificationControllerTests.session(status: .running)
        let waiting = NotificationControllerTests.session(status: .waiting, unread: true)
        for scope in [model.local, remoteScope] { await scope.notifications.sync(running) }
        for scope in [model.local, remoteScope] { await scope.notifications.sync(waiting) }

        // Only the remote's is news (This Mac's is on screen), and it names its host.
        #expect(center.posted.map(\.host) == [remote.ref])
        // (The fixture's stores have no projects: no project name.)
        #expect(center.posted.first?.title == "Studio · main")
        // Only This Mac's is read.
        #expect(Set(center.removed) == [HostSession(host: .local, session: NotificationControllerTests.id)])
    }

    @Test func removingAHostClearsItsDeliveredNotificationsOnly() async throws {
        let hosts = HostScopeFixtures.hosts()
        let studio = try hosts.addHost(name: "Studio", url: HostScopeFixtures.url("studio"))
        let attic = try hosts.addHost(name: "Attic", url: HostScopeFixtures.url("attic"))
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts)
        let center = FakeCenter()
        model.local.notifications.useCenter(center)
        try #require(model.scope(for: studio.ref)).notifications.useCenter(center)
        try #require(model.scope(for: attic.ref)).notifications.useCenter(center)

        try await hosts.removeHost(studio.remote!.id)
        #expect(await HostScopeFixtures.eventually { center.removedHosts == [studio.ref] })
        #expect(model.scope(for: studio.ref) == nil)
        #expect(model.scope(for: attic.ref) != nil)
    }

    @Test func viewingIsKeyedByHostPerWindow() {
        let viewing = ViewingWindows()
        let a = UUID(), b = UUID()
        let studio = HostRef.remote("h-studio")
        viewing.set(a, HostSession(host: .local, session: Self.id))
        viewing.set(b, HostSession(host: studio, session: Self.id))
        #expect(viewing.sessions(on: .local) == [Self.id])
        #expect(viewing.sessions(on: studio) == [Self.id])
        viewing.set(a, nil)
        #expect(viewing.sessions(on: .local).isEmpty)
        #expect(viewing.sessions(on: studio) == [Self.id])
    }

    @Test func everyHostsControllerUsesTheSystemCentreOutsideTests() throws {
        let hosts = HostScopeFixtures.hosts()
        let remote = try hosts.addHost(name: "Studio", url: HostScopeFixtures.url("studio"))
        let service = DaemonLauncherTests.FakeService(.enabled)
        let model = AppModel(options: normalLaunch(), service: service, hosts: hosts)
        let center = try #require(model.systemNotifications)
        #expect(model.local.notifications.center as? UserNotificationCenter === center)
        #expect(try #require(model.scope(for: remote.ref)).notifications.center as? UserNotificationCenter === center)
        // A host added later gets it too.
        let later = try hosts.addHost(name: "Attic", url: HostScopeFixtures.url("attic"))
        model.hostAdded(later)
        #expect(try #require(model.scope(for: later.ref)).notifications.center as? UserNotificationCenter === center)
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
        await model.hosts.stopAll()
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

    // MARK: Hosts

    @Test func unitAndUITestLaunchesKeepHostSecretsInMemory() {
        let unit = LaunchOptions(arguments: ["Percolator"], environment: ["XCTestConfigurationFilePath": "/x"])
        #expect(AppModel.makeSecretStore(options: unit) is InMemorySecretStore)
        #if DEBUG
        let ui = LaunchOptions(arguments: ["Percolator", "-UITesting"], environment: [:])
        #expect(AppModel.makeSecretStore(options: ui) is InMemorySecretStore)
        #endif
        #expect(AppModel.makeSecretStore(options: normalLaunch()) is KeychainSecretStore)
    }

    @Test func theRegistryFileIsInTheAppHomeExceptForHostedUnitTests() {
        let home = URL(filePath: "/tmp/percolator-home-test", directoryHint: .isDirectory)
        #expect(AppModel.registryFile(options: normalLaunch(), home: home) == home.appending(path: "hosts.json"))
        #if DEBUG
        let ui = LaunchOptions(arguments: ["Percolator", "-UITesting"], environment: [:])
        #expect(AppModel.registryFile(options: ui, home: home) == home.appending(path: "hosts.json"))
        // A hosted unit-test run never reads (or moves aside) the real home's hosts.json.
        let unit = LaunchOptions(arguments: ["Percolator"], environment: ["XCTestConfigurationFilePath": "/x"])
        let file = AppModel.registryFile(options: unit, home: home)
        #expect(file.lastPathComponent == "hosts.json")
        #expect(!file.path.hasPrefix(home.path))
        #expect(!file.path.hasPrefix(PercolatorHome.root().path))
        #endif
    }

    @Test func theDefaultModelUnderUnitTestsHasOnlyThisMac() {
        let model = AppModel()
        #expect(model.hosts.remotes.isEmpty)
        #expect(model.scopes.map(\.ref) == [.local])
    }

    @Test func aMissingHostsFileMeansOnlyThisMac() {
        let file = HostScopeFixtures.directory().appending(path: "hosts.json")
        let model = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts(file: file))
        #expect(model.hosts.registry.loadProblem == nil)
        #expect(model.scopes.map(\.ref) == [.local])
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aCorruptHostsFileStillLeavesThisMacUsable() throws {
        let directory = HostScopeFixtures.directory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "hosts.json")
        try Data("not json".utf8).write(to: file)
        let model = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts(file: file))
        #expect(model.hosts.registry.loadProblem == .corrupt)
        #expect(model.scopes.map(\.ref) == [.local])
        #expect(model.scope(for: nil) === model.local)
    }

    @Test func registeredDefaultsKeepWindowsOnQuit() {
        #expect(PercolatorApp.registeredDefaults["NSQuitAlwaysKeepsWindows"] as? Bool == true)
    }
}
