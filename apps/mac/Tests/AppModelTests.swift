import Foundation
import PercolatorProtocol
import PercolatorClient
import Synchronization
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
        // Never enabled after registering: no real `launchctl kickstart` from a test.
        service.statusAfterRegister = .requiresApproval
        let hosts = awaitingHosts(replacer: FakeReplacer())
        let model = AppModel(options: normalLaunch(), service: service, hosts: hosts)
        #expect(model.replacer === model.launcher)
        #expect(await HostScopeFixtures.eventually { hosts.local.store.awaitingReplace })
        await model.replaceDaemon()
        #expect(service.unregisterCalls == 1)
        #expect(service.registerCalls == 1)
        await hosts.local.store.stop()
    }

    // MARK: Version mismatch (#77)

    /// This Mac's store, started, whose daemon has a live terminal: the hook declines, so it awaits the person.
    private func awaitingHosts(replacer: FakeReplacer) -> HostsStore {
        let hosts = HostScopeFixtures.hosts(
            local: MismatchConnector(details: Self.details(protocol: ProtocolVersion.current - 1, terminals: 1)),
            onLocalVersionMismatch: AppModel.versionMismatchHook(replacer: replacer)
        )
        hosts.local.store.start()
        return hosts
    }

    @Test func aConfirmedReplaceRestartsWhileTheMismatchAwaitsThePerson() async {
        let replacer = FakeReplacer()
        let hosts = awaitingHosts(replacer: replacer)
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts, replacer: replacer)
        #expect(await HostScopeFixtures.eventually { hosts.local.store.awaitingReplace })
        await model.replaceDaemon()
        #expect(replacer.restarts == 1)
        #expect(!model.isReplacing)
        await hosts.local.store.stop()
    }

    @Test func aConfirmedReplaceRestartsWhileTheMismatchPersists() async {
        let replacer = FakeReplacer()
        // An idle older daemon: the hook replaces it, the retry still differs, so the mismatch persists.
        let hosts = HostsStore(
            local: MismatchConnector(details: Self.details(protocol: ProtocolVersion.current - 1)),
            onLocalVersionMismatch: AppModel.versionMismatchHook(replacer: replacer),
            registry: HostRegistry(
                file: HostScopeFixtures.directory().appending(path: "hosts.json"), secrets: InMemorySecretStore()
            ),
            backoff: Backoff(initial: .milliseconds(10), maximum: .milliseconds(10))
        ) { _, _ in NeverConnects() }
        hosts.local.store.start()
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts, replacer: replacer)
        #expect(await HostScopeFixtures.eventually { hosts.local.store.mismatchPersists })
        #expect(replacer.restarts == 1)
        await model.replaceDaemon()
        #expect(replacer.restarts == 2)
        // The person acted: the store starts a new streak at once, so the hook is asked again under the same policy
        // (it replaces the idle older daemon once more) and, as it still differs, the mismatch persists again.
        #expect(await HostScopeFixtures.eventually { replacer.restarts == 3 && hosts.local.store.mismatchPersists })
        #expect(replacer.restarts == 3)
        await hosts.local.store.stop()
    }

    /// After a confirmed replace the store reconnects at once, not after the backoff (60 s here): otherwise the banner
    /// would keep offering Replace for a daemon that was already replaced.
    @Test func aConfirmedReplaceReconnectsAtOnce() async {
        let replaced = ReplacedFlag()
        let replacer = FlagReplacer(flag: replaced)
        // A daemon with a live terminal: the hook declines, so it awaits the person; once replaced it welcomes.
        let hosts = HostScopeFixtures.hosts(
            local: MismatchUntilReplaced(flag: replaced, details: Self.details(protocol: ProtocolVersion.current - 1, terminals: 1)),
            onLocalVersionMismatch: AppModel.versionMismatchHook(replacer: replacer)
        )
        hosts.local.store.start()
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts, replacer: replacer)
        #expect(await HostScopeFixtures.eventually { hosts.local.store.awaitingReplace })
        await model.replaceDaemon()
        #expect(replaced.value)
        #expect(!model.isReplacing)
        #expect(await HostScopeFixtures.eventually { hosts.local.store.connection == .connected(daemonVersion: "test-here") })
        #expect(!hosts.local.store.awaitingReplace)
        #expect(hosts.local.store.mismatch == nil)
        await hosts.local.store.stop()
    }

    final class ReplacedFlag: Sendable {
        private let state = Mutex(false)
        var value: Bool { state.withLock { $0 } }
        func set() { state.withLock { $0 = true } }
    }

    final class FlagReplacer: DaemonReplacing {
        let flag: ReplacedFlag
        init(flag: ReplacedFlag) { self.flag = flag }
        func restart() async { flag.set() }
    }

    /// A daemon that refuses every hello with a version mismatch until the replacer ran, then welcomes.
    struct MismatchUntilReplaced: DaemonConnecting {
        let flag: ReplacedFlag
        let details: VersionMismatch?
        func connect() async throws -> any DaemonLink {
            guard flag.value else { throw ProtocolError(code: .versionMismatch, message: "protocol differs", mismatch: details) }
            return HostScopeFixtures.StaticLink(host: "here")
        }
    }

    /// The alert may outlive the mismatch (the daemon was replaced elsewhere): a matching daemon is never restarted.
    @Test func aConfirmedReplaceDoesNothingOnceTheMismatchIsGone() async {
        let replacer = FakeReplacer()
        let hosts = awaitingHosts(replacer: replacer)
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts, replacer: replacer)
        #expect(await HostScopeFixtures.eventually { hosts.local.store.awaitingReplace })
        await hosts.local.store.stop()
        #expect(!hosts.local.store.awaitingReplace)
        await model.replaceDaemon()
        #expect(replacer.restarts == 0)
        // Never mismatched at all.
        let idle = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts(), replacer: replacer)
        await idle.replaceDaemon()
        #expect(replacer.restarts == 0)
    }

    final class FakeReplacer: DaemonReplacing {
        private(set) var restarts = 0
        func restart() async { restarts += 1 }
    }

    /// A daemon that refuses every hello with a version mismatch.
    struct MismatchConnector: DaemonConnecting {
        let details: VersionMismatch?
        func connect() async throws -> any DaemonLink {
            throw ProtocolError(code: .versionMismatch, message: "protocol differs", mismatch: details)
        }
    }

    static func details(protocol version: Int, terminals: Int? = 0, agents: Int? = 0) -> VersionMismatch {
        VersionMismatch(daemonVersion: "0.9", protocolVersion: version, runningTerminals: terminals, busyAgents: agents)
    }

    @Test func theHookReplacesOnlyAnIdleOlderDaemon() async {
        let current = ProtocolVersion.current
        let cases: [(VersionMismatch?, Bool)] = [
            (Self.details(protocol: current - 1), true),
            (Self.details(protocol: current - 1, terminals: 1), false),
            (Self.details(protocol: current - 1, agents: 2), false),
            (Self.details(protocol: current - 1, terminals: nil), false),
            (Self.details(protocol: current + 1), false),
            (nil, false),
        ]
        for (details, replaces) in cases {
            let replacer = FakeReplacer()
            let hook = AppModel.versionMismatchHook(replacer: replacer)
            let replaced = await hook(MismatchInfo(message: "x", details: details))
            #expect(replaced == replaces)
            #expect(replacer.restarts == (replaces ? 1 : 0))
        }
    }

    @Test func withoutAReplacerTheHookNeverClaimsItReplaced() async {
        let hook = AppModel.versionMismatchHook(replacer: nil)
        #expect(await hook(MismatchInfo(message: "x", details: Self.details(protocol: ProtocolVersion.current - 1))) == false)
    }

    @Test func anIdleOlderDaemonIsReplacedOnceThroughTheStore() async {
        let replacer = FakeReplacer()
        let hosts = HostScopeFixtures.hosts(
            local: MismatchConnector(details: Self.details(protocol: ProtocolVersion.current - 1)),
            onLocalVersionMismatch: AppModel.versionMismatchHook(replacer: replacer)
        )
        let store = hosts.local.store
        store.start()
        #expect(await HostScopeFixtures.eventually { replacer.restarts == 1 })
        #expect(!store.awaitingReplace)
        await store.stop()
        #expect(replacer.restarts == 1)
    }

    @Test func aDaemonWithALiveTerminalWaitsForThePerson() async {
        let replacer = FakeReplacer()
        let hosts = HostScopeFixtures.hosts(
            local: MismatchConnector(details: Self.details(protocol: ProtocolVersion.current - 1, terminals: 1)),
            onLocalVersionMismatch: AppModel.versionMismatchHook(replacer: replacer)
        )
        let store = hosts.local.store
        store.start()
        #expect(await HostScopeFixtures.eventually { store.awaitingReplace })
        #expect(replacer.restarts == 0)
        await store.stop()
    }

    @Test func aNewerDaemonIsNeverReplacedOnItsOwn() async {
        let replacer = FakeReplacer()
        let hosts = HostScopeFixtures.hosts(
            local: MismatchConnector(details: Self.details(protocol: ProtocolVersion.current + 1)),
            onLocalVersionMismatch: AppModel.versionMismatchHook(replacer: replacer)
        )
        let store = hosts.local.store
        store.start()
        #expect(await HostScopeFixtures.eventually { store.awaitingReplace })
        #expect(replacer.restarts == 0)
        await store.stop()
    }

    @Test func theUITestReplacerLeavesAMarkerInItsHome() async {
        let home = HostScopeFixtures.directory()
        await UITestDaemonReplacer(home: home).restart()
        #expect(FileManager.default.fileExists(atPath: home.appending(path: "ui-test-replace-requested").path))
    }

    /// Never resolves the real home: `home` is a temp directory.
    @Test func theReplacerIsTheLauncherElseTheUITestStandInElseNone() {
        let home = HostScopeFixtures.directory()
        let launcher = DaemonLauncher(service: DaemonLauncherTests.FakeService(.enabled))
        #expect(AppModel.makeReplacer(launcher: launcher, options: normalLaunch(), home: home) === launcher)
        #if DEBUG
        let ui = LaunchOptions(arguments: ["Percolator", "-UITesting", "-SkipDaemonRegistration"], environment: [:])
        let standIn = AppModel.makeReplacer(launcher: nil, options: ui, home: home) as? UITestDaemonReplacer
        #expect(standIn?.home == home)
        #endif
        #expect(AppModel.makeReplacer(launcher: nil, options: HostScopeFixtures.options(), home: home) == nil)
        // A hosted unit-test run has neither.
        #expect(AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts()).replacer == nil)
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
