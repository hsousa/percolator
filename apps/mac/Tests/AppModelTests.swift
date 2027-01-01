import AppKit
import Foundation
import PercolatorProtocol
import PercolatorClient
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct AppModelTests {
    static let id = SessionID(host: HostID(rawValue: "h"), local: "s")

    static let here = HostSession(host: .local, session: id)
    static let otherID = SessionID(host: HostID(rawValue: "h"), local: "s2")

    /// The flush points of the debounced window-state copy (#631): resigning active and quitting write it at once.
    @Test func resigningActiveAndTerminatingFlushTheWindowStateCopy() {
        let model = AppModel()
        model.windows.save(ClientSceneState(drafts: ["a": "1"]), for: UUID())
        #expect(model.windows.hasPendingWrite)
        model.willResignActive()
        #expect(!model.windows.hasPendingWrite)

        model.windows.save(ClientSceneState(drafts: ["a": "2"]), for: UUID())
        model.willTerminate()
        #expect(!model.windows.hasPendingWrite)
    }

    @Test func aRequestedSelectionIsTakenExactlyOnce() {
        let model = AppModel()
        model.requestSelection(host: .local, session: Self.id)
        #expect(model.takePendingSelection() == Self.here)
        #expect(model.takePendingSelection() == nil)
    }

    /// #865: the palette's Open in New Window opens a window, which takes the session once; the active window's
    /// pending selection stays untouched (it would otherwise take it first).
    @Test func openInNewWindowOpensOneAndItsSelectionIsTakenOnce() {
        let model = AppModel()
        var opened = 0
        model.openMainWindow = { opened += 1 }
        model.openInNewWindow(host: .local, session: Self.id)
        #expect(opened == 1)
        #expect(model.pendingSelection == nil)
        #expect(model.takeNewWindowSelection() == Self.here)
        #expect(model.takeNewWindowSelection() == nil)
    }

    @Test func withNoWayToOpenAWindowNothingWaitsForTheNextOne() {
        let model = AppModel()
        model.openInNewWindow(host: .local, session: Self.id)
        #expect(model.takeNewWindowSelection() == nil)
    }

    @Test func aNewWindowSelectionOnAnUnknownHostIsDropped() {
        let model = AppModel()
        model.openMainWindow = {}
        model.openInNewWindow(host: .remote("gone"), session: Self.id)
        #expect(model.takeNewWindowSelection() == nil)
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

    /// #728: each host's store gets the sessions on-screen windows show on that host (`session.visible`), a window that
    /// leaves the screen drops out, and a host added later starts from what windows already show on it.
    @Test func onScreenWindowsSetEachHostsVisibleSessions() throws {
        let hosts = HostScopeFixtures.hosts()
        let studio = try hosts.addHost(name: "Studio", url: HostScopeFixtures.url("studio"))
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts)
        let studioScope = try #require(model.scope(for: studio.ref))
        let mac = UUID(), other = UUID()
        model.setOnScreen(mac, Self.here)
        model.setOnScreen(other, HostSession(host: studio.ref, session: Self.otherID))
        #expect(model.local.store.visibleSessions == [Self.id])
        #expect(studioScope.store.visibleSessions == [Self.otherID])
        model.setOnScreen(mac, nil) // minimized, hidden or closed
        #expect(model.local.store.visibleSessions.isEmpty)
        #expect(studioScope.store.visibleSessions == [Self.otherID])

        let attic = try hosts.addHost(name: "Attic", url: HostScopeFixtures.url("attic"))
        model.setOnScreen(mac, HostSession(host: attic.ref, session: Self.id))
        model.reconcileScopes()
        #expect(try #require(model.scope(for: attic.ref)).store.visibleSessions == [Self.id])
    }

    /// Without this the daemon takes every panel tab for hidden: its events only mark it stale and its timer backs off.
    @Test func onScreenWindowsSetEachHostsVisiblePanelTabs() throws {
        let hosts = HostScopeFixtures.hosts()
        let studio = try hosts.addHost(name: "Studio", url: HostScopeFixtures.url("studio"))
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts)
        let panel = PanelTabID(host: Self.id.host, local: "p")
        let window = UUID()
        model.setOnScreen(window, Self.here, panelTabs: [panel])
        #expect(model.local.store.visiblePanelTabs == [panel])
        #expect(try #require(model.scope(for: studio.ref)).store.visiblePanelTabs.isEmpty)
        model.setOnScreen(window, nil)
        #expect(model.local.store.visiblePanelTabs.isEmpty)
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

    // MARK: Person approvals (#492)

    @Test func clickingAPersonApprovalNotificationShowsItsHostOnce() throws {
        let hosts = HostScopeFixtures.hosts()
        let remote = try hosts.addHost(name: "Studio", url: HostScopeFixtures.url("studio"))
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts)
        let brought = Counter()
        model.bringForward = { brought.value += 1 }
        model.showPersonApproval(host: remote.ref)
        #expect(brought.value == 1)
        #expect(model.pendingHostSelection == remote.ref)
        #expect(model.takePendingHostSelection() == remote.ref)
        #expect(model.takePendingHostSelection() == nil)
    }

    @Test func aPersonApprovalClickForAGoneHostOnlyBringsTheAppForward() async throws {
        let hosts = HostScopeFixtures.hosts()
        let remote = try hosts.addHost(name: "Studio", url: HostScopeFixtures.url("studio"))
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts)
        let brought = Counter()
        model.bringForward = { brought.value += 1 }
        model.showPersonApproval(host: .remote("h-gone"))
        #expect(brought.value == 1)
        #expect(model.takePendingHostSelection() == nil)
        // Removed after the click, before a window took it: dropped.
        model.showPersonApproval(host: remote.ref)
        try await hosts.removeHost(remote.remote!.id)
        #expect(model.takePendingHostSelection() == nil)
    }

    @Test func personApprovalWindowReportsAreKeptPerWindowUntilClosed() {
        let model = AppModel()
        let a = UUID(), b = UUID()
        let report = PersonApprovalWindow(host: .local, active: true, eligible: true)
        model.personApprovalWindowChanged(a, report)
        model.personApprovalWindowChanged(b, PersonApprovalWindow(host: .local, active: false, eligible: false, presenting: "r"))
        #expect(model.personApprovalWindows.count == 2)
        #expect(model.personApprovalWindows[a] == report)
        model.personApprovalWindowClosed(b)
        #expect(Array(model.personApprovalWindows.keys) == [a])
    }

    /// Two hosts reporting the same SessionID (HostIDs aren't unique across Macs): viewing it on one host reads only
    /// that host's session (removes only its delivered notification) and is in only that host's viewing set.
    @Test func viewingASessionOnOneHostReadsOnlyThatHostsSession() async throws {
        let hosts = HostScopeFixtures.hosts()
        let remote = try hosts.addHost(name: "Studio", url: HostScopeFixtures.url("studio"))
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts)
        let remoteScope = try #require(model.scope(for: remote.ref))
        let center = FakeCenter()
        model.local.notifications.useCenter(center)
        remoteScope.notifications.useCenter(center)

        model.setViewing(UUID(), Self.here)
        // Every host re-read (This Mac's, then the remote's): only This Mac's is read.
        await model.viewingRead?.value
        #expect(center.removed == [HostSession(host: .local, session: Self.id)])
        // Each host's controller (and so its store's filter) sees only what windows show on that host.
        #expect(model.viewingSessions == [Self.here])
    }

    /// ADR 0056: a click on an agent's notification asks for its session on that agent's tab.
    @Test func clickingAnAgentsNotificationAsksForItsTab() async {
        let model = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts())
        model.bringForward = {}
        let agent = AgentID(host: Self.id.host, local: "b")
        await model.handleNotification(.open(.session(Self.here, agent: agent)))
        #expect(model.pendingSelection == Self.here && model.routes.agent == agent)
    }

    @Test func withoutARealCentreNoKindIsAskedFor() {
        let model = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts())
        #expect(model.notificationSettings.kinds.isEmpty)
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
        let model = AppModel(options: normalLaunch(), service: service, connector: NeverConnects(), launchctl: { _ in 0 })
        model.start()
        model.start()
        #expect(model.hasStarted)
        #expect(service.registerCalls == 1)
        await model.hosts.stopAll()
    }

    /// Records `launchctl` calls (never a real one from a test).
    final class LaunchctlLog: Sendable {
        private let calls = Mutex<[[String]]>([])
        var all: [[String]] { calls.withLock { $0 } }
        /// The calls that start or restart the job (not the `print` that checks on it afterwards).
        var kicks: [[String]] { all.filter { $0.first == "kickstart" } }
        func record(_ arguments: [String]) { calls.withLock { $0.append(arguments) } }
    }

    @Test func openingTheAppStartsAStoppedDaemon() async {
        let log = LaunchctlLog()
        let service = DaemonLauncherTests.FakeService(.enabled)
        let model = AppModel(
            options: normalLaunch(), service: service, hosts: HostScopeFixtures.hosts(), launchctl: { log.record($0); return 0 }
        )
        model.start()
        #expect(await HostScopeFixtures.eventually { log.kicks.count == 1 })
        #expect(log.kicks == [["kickstart", "gui/\(getuid())/\(DaemonIdentity.label)"]])
        await model.hosts.stopAll()
    }

    @Test func aRegistrationThatNeedsApprovalStartsNothing() async {
        let log = LaunchctlLog()
        let service = DaemonLauncherTests.FakeService(.requiresApproval)
        let model = AppModel(
            options: normalLaunch(), service: service, hosts: HostScopeFixtures.hosts(), launchctl: { log.record($0); return 0 }
        )
        model.start()
        // Waits for a start `start()` would have asked for, so a lost `.enabled` check fails here rather than
        // racing the spawned task.
        await model.daemonStart?.value
        #expect(model.daemonStart == nil)
        #expect(log.all.isEmpty)
        await model.hosts.stopAll()
    }

    // MARK: Launch with no window (#110)

    @Test func withNoWindowTheLaunchCapturedOpenerOpensOne() {
        let model = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts())
        let opened = Counter(), activated = Counter()
        model.activateApp = { activated.value += 1 }
        model.openMainWindow = { opened.value += 1 }
        model.bringAppForward(windows: [])
        #expect(opened.value == 1)
        #expect(activated.value == 1)
    }

    @Test func withoutAnOpenerBringingForwardOnlyActivates() {
        let model = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts())
        let activated = Counter()
        model.activateApp = { activated.value += 1 }
        model.bringAppForward(windows: [])
        #expect(activated.value == 1)
    }

    @Test func launchingFromTheMenuBarAndAWindowStartsOnceAndDeliversAnEarlyLinkOnce() async {
        let service = DaemonLauncherTests.FakeService(.notRegistered)
        let model = AppModel(options: normalLaunch(), service: service, connector: NeverConnects(), launchctl: { _ in 0 })
        let brought = Counter()
        model.bringForward = { brought.value += 1 }
        let delegate = AppDelegate()
        // Opened before anything attached (a cold launch by the menu bar helper's link).
        delegate.application(NSApplication.shared, open: [AppURLRoute.sessionURL(Self.id)])
        // The menu bar's hook (at launch) and then a window's `.task`.
        model.launch(delegate: delegate)
        model.launch(delegate: delegate)
        #expect(model.hasStarted)
        #expect(service.registerCalls == 1)
        #expect(brought.value == 1)
        #expect(model.routes.link == .session(Self.id))
        await model.hosts.stopAll()
    }

    @Test func launchWorkWaitsForTheEndOfLaunchingAndRunsOnce() {
        let delegate = AppDelegate()
        let runs = Counter()
        delegate.whenLaunched { runs.value += 1 }
        delegate.whenLaunched { runs.value += 100 }
        #expect(runs.value == 0)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        #expect(runs.value == 1)
        delegate.whenLaunched { runs.value += 100 }
        #expect(runs.value == 1)
    }

    @Test func launchWorkAskedForAfterLaunchingRunsOnTheNextTurn() async {
        let delegate = AppDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let runs = Counter()
        delegate.whenLaunched { runs.value += 1 }
        // Not inside the asking call (a commands body).
        #expect(runs.value == 0)
        #expect(await HostScopeFixtures.eventually { runs.value == 1 })
    }

    static let kickstart = ["kickstart", "gui/\(getuid())/\(DaemonIdentity.label)"]

    /// Connects only once `isUp` (a daemon that comes up late, or never).
    final class ComesUp: DaemonConnecting, Sendable {
        private let up: Mutex<Bool>
        init(_ up: Bool = false) { self.up = Mutex(up) }
        var isUp: Bool {
            get { up.withLock { $0 } }
            set { up.withLock { $0 = newValue } }
        }

        func connect() async throws -> any DaemonLink {
            guard isUp else { throw ClientError.connectionClosed }
            return HostScopeFixtures.StaticLink(host: "mac")
        }
    }

    /// Start Daemon's wait between attempts, ended by the condition it waits for: This Mac's store has finished the
    /// attempt in flight (it is no longer `.connecting`). `before` runs first, on each wait.
    private func settlingSleep(
        _ model: AppModel, before: @escaping @MainActor @Sendable () async -> Void = {}
    ) -> @Sendable (Duration) async throws -> Void {
        let store = model.local.store
        return { _ in
            await before()
            _ = await HostScopeFixtures.eventually { store.connection != .connecting }
        }
    }

    private func startModel(
        connector: any DaemonConnecting, service: DaemonLauncherTests.FakeService = DaemonLauncherTests.FakeService(.enabled),
        launchctl: @escaping @Sendable ([String]) async -> LaunchctlResult
    ) -> AppModel {
        AppModel(
            options: normalLaunch(), service: service,
            hosts: HostScopeFixtures.hosts(local: connector), launchctl: launchctl
        )
    }

    @Test func startDaemonStartsTheJobThenReconnects() async {
        let log = LaunchctlLog()
        let model = startModel(connector: ComesUp(true), launchctl: { log.record($0); return 0 })
        model.startRetrySleep = settlingSleep(model)
        await model.startDaemon()
        #expect(log.kicks == [Self.kickstart])
        #expect(model.store.connection == .connected(daemonVersion: "test-mac"))
        #expect(!model.isStartingDaemon)
        #expect(!model.startDaemonFailed)
        await model.hosts.stopAll()
    }

    /// The quit daemon was still shutting down at the first kickstart (a no-op then): Start Daemon asks again, and
    /// reconnects the store, until the new daemon answers.
    @Test func startDaemonAsksAgainUntilTheDaemonAnswers() async {
        let log = LaunchctlLog()
        let connector = ComesUp()
        let model = startModel(connector: connector, launchctl: { arguments in
            log.record(arguments)
            // The old daemon has exited by the third ask: launchd starts the new one.
            if log.kicks.count == 3 { connector.isUp = true }
            return 0
        })
        model.startRetrySleep = settlingSleep(model)
        await model.startDaemon()
        #expect(log.kicks == [Self.kickstart, Self.kickstart, Self.kickstart])
        #expect(model.store.connection == .connected(daemonVersion: "test-mac"))
        #expect(!model.startDaemonFailed)
        #expect(!model.isStartingDaemon)
        await model.hosts.stopAll()
    }

    /// Connected to the quitting daemon in its last moments: that link ends, so Start Daemon carries on asking.
    @Test func aConnectionThatDropsAtOnceDoesNotEndStartDaemon() async {
        let log = LaunchctlLog()
        let connector = ComesUp(true)
        let model = startModel(connector: connector, launchctl: { log.record($0); return 0 })
        let waits = Counter()
        model.startRetrySleep = settlingSleep(model) {
            waits.value += 1
            // After the first look (connected), the old daemon exits: its link ends and the reconnect finds nothing;
            // launchd starts the new daemon at the next ask.
            if waits.value == 2 {
                connector.isUp = false
                await model.store.restart()
                _ = await HostScopeFixtures.eventually { model.store.connection != .connecting }
                connector.isUp = true
            }
        }
        await model.startDaemon()
        #expect(log.kicks.count == 2)
        #expect(model.store.connection == .connected(daemonVersion: "test-mac"))
        #expect(!model.startDaemonFailed)
        await model.hosts.stopAll()
    }

    @Test func aStartThatNeverConnectsGivesUpAndOffersStartAgain() async {
        let log = LaunchctlLog()
        let connector = ComesUp()
        let model = startModel(connector: connector, launchctl: { log.record($0); return 0 })
        model.startRetrySleep = settlingSleep(model)
        await model.startDaemon()
        #expect(log.kicks.count == AppModel.startAttempts)
        #expect(model.startDaemonFailed)
        #expect(!model.isStartingDaemon)
        let banner = ConnectionBannerModel(
            connection: model.store.connection, mismatch: nil, awaitingReplace: false, mismatchPersists: false,
            isStartingDaemon: model.isStartingDaemon, startFailed: model.startDaemonFailed, launchState: model.launchState,
            canReplace: true, app: ConnectionBannerModelTests.app
        )
        #expect(banner.message == "The daemon didn't start.")
        #expect(banner.action == .startDaemon)
        // The daemon comes up later after all: once This Mac connects, the failure is gone.
        connector.isUp = true
        await model.store.restart()
        #expect(await HostScopeFixtures.eventually { !model.startDaemonFailed })
        await model.hosts.stopAll()
    }

    @Test func aSecondStartDaemonWhileOneRunsDoesNothing() async {
        let log = LaunchctlLog()
        let model = startModel(connector: ComesUp(), launchctl: { log.record($0); return 0 })
        let sleep = ManualSleep()
        model.startRetrySleep = sleep.sleeper
        let first = Task { await model.startDaemon() }
        #expect(await HostScopeFixtures.eventually { sleep.pending(AppModel.startRetryInterval) == 1 })
        #expect(model.isStartingDaemon)
        await model.startDaemon()
        #expect(log.kicks.count == 1)
        #expect(sleep.pending(AppModel.startRetryInterval) == 1)
        first.cancel()
        await first.value
        #expect(!model.isStartingDaemon)
        await model.hosts.stopAll()
    }

    @Test func aStartDaemonWhoseJobIsMissingRegistersItThenReconnects() async {
        let service = DaemonLauncherTests.FakeService(.notRegistered)
        let model = startModel(connector: ComesUp(true), service: service, launchctl: DaemonLauncherTests.kickstartFailsUntilRegistered)
        model.startRetrySleep = settlingSleep(model)
        await model.startDaemon()
        #expect(service.registerCalls == 1)
        #expect(model.launchState == .enabled)
        #expect(model.store.connection == .connected(daemonVersion: "test-mac"))
        await model.hosts.stopAll()
    }

    @Test func aStartDaemonThatNeedsApprovalStopsAsking() async {
        let log = LaunchctlLog()
        let service = DaemonLauncherTests.FakeService(.notRegistered)
        service.statusAfterRegister = .requiresApproval
        let model = startModel(connector: ComesUp(), service: service, launchctl: { log.record($0); return 113 })
        model.startRetrySleep = settlingSleep(model)
        await model.startDaemon()
        #expect(log.kicks.count == 1)
        #expect(model.launchState == .requiresApproval)
        #expect(!model.startDaemonFailed)
        await model.hosts.stopAll()
    }

    // MARK: Stale or missing job (#1242)

    @Test func openingTheAppRepairsAnEnabledServiceWhoseJobIsMissing() async {
        let launchd = DaemonLauncherTests.FakeLaunchd(.missing)
        let service = DaemonLauncherTests.RepairingService(launchd)
        let model = AppModel(
            options: normalLaunch(), service: service, hosts: HostScopeFixtures.hosts(), launchctl: { await launchd.run($0) }
        )
        model.start()
        await model.daemonStart?.value
        #expect(service.inner.unregisterCalls == 1)
        #expect(service.inner.registerCalls == 1)
        #expect(model.launchState == .enabled)
        await model.hosts.stopAll()
    }

    /// A repair at launch that didn't take: the banner says so and offers Login Items; Start Daemon is a new attempt,
    /// so it may repair once more, but never loops.
    @Test func aFailedRepairShowsInTheBannerAndStartDaemonTriesOnceMore() async {
        let launchd = DaemonLauncherTests.FakeLaunchd(.spawnFailing, afterRepair: .spawnFailing)
        let service = DaemonLauncherTests.RepairingService(launchd)
        let connector = ComesUp()
        let model = AppModel(
            options: normalLaunch(), service: service, hosts: HostScopeFixtures.hosts(local: connector),
            launchctl: { await launchd.run($0) }
        )
        model.start()
        await model.daemonStart?.value
        #expect(model.launchState == .repairFailed)
        let banner = ConnectionBannerModel(
            connection: model.store.connection, mismatch: nil, awaitingReplace: false, mismatchPersists: false,
            launchState: model.launchState, canReplace: true, app: ConnectionBannerModelTests.app
        )
        #expect(banner.action == .openSettings)
        model.startRetrySleep = settlingSleep(model)
        await model.startDaemon()
        #expect(service.inner.unregisterCalls == 2)
        #expect(model.launchState == .repairFailed)
        // The person turned it off and on in Login Items: once This Mac connects, the failure is gone.
        connector.isUp = true
        await model.store.restart()
        #expect(await HostScopeFixtures.eventually { model.launchState == .enabled })
        await model.hosts.stopAll()
    }

    @Test func withoutALauncherStartDaemonOnlyReconnects() async {
        let model = AppModel(options: HostScopeFixtures.options(started: true), hosts: HostScopeFixtures.hosts())
        #expect(model.launcher == nil)
        await model.startDaemon()
        #expect(model.store.isRunning)
        await model.hosts.stopAll()
    }

    @Test func theDockBadgeFollowsWaitingSessions() async {
        let hosts = HostScopeFixtures.hosts(
            local: HostScopeFixtures.SessionsConnector(host: "mac", sessions: [(.waiting, false), (.waiting, true), (.running, false)])
        )
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts)
        var labels: [String?] = []
        model.setDockBadge = { labels.append($0) }
        hosts.local!.store.start()
        #expect(await HostScopeFixtures.eventually { labels.last == "2" })
        #expect(AppModel.dockBadge(for: AttentionCounts(running: 3, waiting: 0)) == nil)
        #expect(AppModel.dockBadge(for: AttentionCounts(running: 0, waiting: 1)) == "1")
        await hosts.local!.store.stop()
    }

    /// Before This Mac's daemon answered (no host id yet) a link waits for the hosts; when none answers it is taken as given:
    /// the window resolves it later.
    @Test func aSessionLinkBeforeTheAppHasConnectedWaitsThenIsTakenAsGiven() async {
        let clock = ManualClock()
        let routes = PendingRoutes(clock: clock)
        let model = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts(), routes: routes)
        var brought = 0
        model.bringForward = { brought += 1 }
        model.store.start()
        model.openURL(AppURLRoute.sessionURL(Self.id))
        #expect(brought == 1)
        #expect(model.pendingInvitation == nil)
        #expect(!model.hosts.linksSettled && model.takePendingLinkTarget() == nil)
        await clock.waitForSleepers()
        clock.advance(by: routes.remoteWait)
        #expect(await HostScopeFixtures.eventually { routes.linkWaitOver })
        #expect(model.takePendingLinkTarget() == .show(Self.here))
        #expect(model.takePendingLinkTarget() == nil, "one-shot")
        await model.hosts.stopAll()
    }

    /// Another Mac can have this one's host id: its session's link must not lead to This Mac.
    @Test func aSessionThisMacDoesNotHaveIsLookedForOnEveryHost() async {
        let hosts = HostScopeFixtures.hosts(local: HostScopeFixtures.Connects(host: "this-mac"))
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts)
        model.bringForward = {}
        hosts.local!.store.start()
        #expect(await HostScopeFixtures.eventually { model.store.hostID != nil })
        let twin = SessionID(host: HostID(rawValue: "this-mac"), local: "elsewhere")
        model.openURL(AppURLRoute.sessionURL(twin))
        #expect(model.pendingSelection == nil && model.routes.link == .session(twin))
        #expect(model.takePendingLinkTarget() == .show(HostSession(host: .local, session: twin)), "no host has it: as given")
        await hosts.local!.store.stop()
    }

    /// The person went elsewhere while the issue's title was looked up (#1709): nothing opens over that.
    @Test func startingFromALinkStopsWhenThePersonMovesOn() async throws {
        let item = try #require(WorkItemRecognizer.item(for: "https://github.com/acme/demo/issues/42"))
        let hosts = HostScopeFixtures.hosts(local: HostScopeFixtures.Connects(host: "this-mac"))
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts)
        hosts.local!.store.start()
        #expect(await HostScopeFixtures.eventually { model.store.hostID != nil })
        for movesOn in [false, true] {
            let scene = SceneModel()
            WorkItemActions.start(item, fromLinkIn: scene, app: model)
            #expect(scene.workItemStarter.pending != nil)
            if movesOn { scene.selectedSessionID = Self.id }
            #expect(await HostScopeFixtures.eventually { scene.workItemStarter.pending == nil })
            #expect((scene.newSessionRequest?.issue?.item == item) == !movesOn)
        }
        await hosts.local!.store.stop()
    }

    /// A hosted test posing as a normal launch still touches no browser, socket or setting of the developer's own app.
    @Test func aHostedTestNeverUsesTheRealBrowsers() {
        let defaults = UserDefaults(suiteName: "issue-extensions-\(UUID().uuidString)")!
        defaults.set(BrowserFolder.grouping(ChromiumBrowser.all).map(\.id), forKey: IssueExtensions.onKey)
        let extensions = AppModel.makeIssueExtensions(hosts: HostScopeFixtures.hosts(), options: normalLaunch(), defaults: defaults)
        extensions.start()
        #expect(extensions.on.isEmpty && extensions.folders.isEmpty && !extensions.service.isListening && !extensions.service.isListeningToSafari)
    }

    /// An issue's link (#1709) offers New Session once the hosts answered; nothing is asked of a daemon.
    @Test func anIssueLinkLeadsToNewSessionOrTheIssuesSession() async throws {
        let item = try #require(WorkItemRecognizer.item(for: "https://github.com/acme/demo/issues/42"))
        let hosts = HostScopeFixtures.hosts(local: HostScopeFixtures.Connects(host: "this-mac"))
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts)
        var brought = 0
        model.bringForward = { brought += 1 }
        hosts.local!.store.start()
        #expect(await HostScopeFixtures.eventually { model.store.hostID == HostID(rawValue: "this-mac") })
        model.openURL(AppURLRoute.issueURL(item, scheme: AppURLRoute.scheme))
        #expect(brought == 1)
        #expect(model.takePendingLinkTarget() == .start(item))
        await hosts.local!.store.stop()
    }

    @Test func startingFromALinkWithoutAConnectedHostSaysSo() throws {
        let item = try #require(WorkItemRecognizer.item(for: "https://github.com/acme/demo/issues/42"))
        let model = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts())
        let scene = SceneModel()
        WorkItemActions.start(item, fromLinkIn: scene, app: model)
        #expect(scene.errorMessage?.contains("#42") == true && scene.newSessionRequest == nil)
    }

    /// The tests' own home stands in for the browsers' folders: a test never looks at or writes a real one.
    @Test func issueExtensionsStayInTheTestsHome() throws {
        let home = HostScopeFixtures.directory()
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appending(path: "browsers/Vivaldi"), withIntermediateDirectories: true)
        let extensions = AppModel.makeIssueExtensions(
            hosts: HostScopeFixtures.hosts(), options: HostScopeFixtures.options(started: true), defaults: nil, home: home)
        extensions.refresh()
        #expect(extensions.folders.map(\.name) == ["Vivaldi"])
        #expect(extensions.on.isEmpty && !extensions.service.isListening)
        // What the build put into the app.
        #expect(extensions.service.shippedVersion != nil)
        let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/\(IssueLinkHelper.name)")
        #expect(FileManager.default.isExecutableFile(atPath: helper.path))
    }

    /// The Safari extension (#1710) the build put in: the scripts, an id inside the app's (else macOS ignores it) and the app's group.
    @Test func theAppHoldsItsSafariExtension() throws {
        let url = try #require(Bundle.main.builtInPlugInsURL).appending(path: AppModel.safariExtensionName)
        let safari = try #require(Bundle(url: url))
        #expect(safari.bundleIdentifier == Bundle.main.bundleIdentifier.map { "\($0).safari" })
        for file in ["manifest.json", "background.js", "content.js", "github.js", "section.js"] {
            #expect(safari.url(forResource: file, withExtension: nil) != nil, "\(file)")
        }
        let group = Bundle.main.object(forInfoDictionaryKey: SafariIssueLink.groupKey) as? String
        #expect(group?.isEmpty == false && group == safari.object(forInfoDictionaryKey: SafariIssueLink.groupKey) as? String)
    }

    /// Once connected, This Mac's own session is shown at once; one no host has shows nothing.
    @Test func onceConnectedASessionNoHostHasShowsNothing() async {
        let hosts = HostScopeFixtures.hosts(local: HostScopeFixtures.Connects(host: "this-mac"))
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts)
        var brought = 0
        model.bringForward = { brought += 1 }
        hosts.local!.store.start()
        #expect(await HostScopeFixtures.eventually { model.store.hostID == HostID(rawValue: "this-mac") })
        model.openURL(AppURLRoute.sessionURL(Self.id))
        #expect(model.takePendingSelection() == nil)
        #expect(model.takePendingLinkTarget() == .nothing)
        #expect(brought == 1)
        let mine = SessionID(host: HostID(rawValue: "this-mac"), local: "s")
        model.openURL(AppURLRoute.sessionURL(mine))
        #expect(model.takePendingLinkTarget() == .show(HostSession(host: .local, session: mine)))
        #expect(brought == 2)
        await hosts.local!.store.stop()
    }

    @Test func aMalformedSessionLinkChangesNothing() throws {
        let model = AppModel()
        var brought = 0
        model.bringForward = { brought += 1 }
        model.openURL(try #require(URL(string: "\(AppURLRoute.scheme)://session?id=nocolon")))
        #expect(model.takePendingSelection() == nil)
        #expect(model.pendingInvitation == nil)
        #expect(brought == 0)
    }

    @Test func aPairingLinkStillGoesToAddHost() throws {
        let model = AppModel()
        let text = "\(AppURLRoute.scheme)://pair?v=1"
        model.openURL(try #require(URL(string: text)))
        #expect(model.pendingInvitation == text)
        #expect(model.takePendingSelection() == nil)
    }

    /// #707: the menu bar helper's queue rows open This Mac's job window, focusing one already open (`WindowGroup(for:)`).
    @Test func aJobLinkOpensThisMacsJobWindowAndActivates() throws {
        let model = AppModel()
        var opened: [SlotJobWindowID] = []
        var activated = 0
        model.activateApp = { activated += 1 }
        model.setSlotJobOpener { opened.append($0) }
        model.openURL(AppURLRoute.slotJobURL("xcode:7", scheme: AppURLRoute.scheme))
        #expect(opened == [SlotJobWindowID(host: .local, jobID: "xcode:7")])
        #expect(activated == 1)
        #expect(model.takePendingSelection() == nil)
        #expect(model.pendingInvitation == nil)
    }

    /// #1573: the helper's high-CPU notification; the active window takes it, showing This Mac with its sidebar.
    @Test func aQueueSimulatorLinkWaitsForAWindow() {
        let model = AppModel()
        let udid = "BD72CB23-519C-4469-9C00-9EC5647689FC"
        model.openURL(AppURLRoute.queueSimulatorURL(udid))
        #expect(model.pendingInvitation == nil)
        #expect(model.routes.takeQueueSimulator() == udid)
        let scene = SceneModel()
        scene.setSidebarCollapsed(true)
        scene.showInBuildQueue(simulator: udid)
        #expect(!scene.sidebarCollapsed)
        #expect(scene.selectedHost == .local)
        #expect(scene.queueRequest?.simulator == udid)
        scene.selectHost(.remote("mini"))
        #expect(scene.queueRequest == nil, "it doesn't wait for a later switch back")
    }

    /// A link that launched the app arrives before any scene gave the model its opener: it waits for it, once, and
    /// opens after the setter returns (the setter runs inside a Commands body: no window opens during a view update).
    @Test func aJobLinkBeforeTheOpenerWaitsForIt() async {
        let model = AppModel()
        model.activateApp = {}
        model.openURL(AppURLRoute.slotJobURL("xcode:7", scheme: AppURLRoute.scheme))
        model.openURL(AppURLRoute.slotJobURL("vm:2", scheme: AppURLRoute.scheme))
        var opened: [SlotJobWindowID] = []
        model.setSlotJobOpener { opened.append($0) }
        #expect(opened.isEmpty, "opened inside the setter")
        model.setSlotJobOpener { opened.append($0) }
        #expect(await HostScopeFixtures.eventually { !opened.isEmpty })
        #expect(opened == [SlotJobWindowID(host: .local, jobID: "vm:2")], "the newest link wins")
        #expect(await HostScopeFixtures.eventually { model.pendingSlotJobOpen == nil })
        #expect(opened.count == 1, "a pending job opens once")
    }

    @Test func aMalformedJobLinkOpensNothing() throws {
        let model = AppModel()
        var opened = 0
        model.setSlotJobOpener { _ in opened += 1 }
        model.openURL(try #require(URL(string: "\(AppURLRoute.scheme)://slot-job?id=../../etc")))
        #expect(opened == 0)
        #expect(model.pendingInvitation == nil)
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
        #expect(await HostScopeFixtures.eventually { hosts.local!.store.awaitingReplace })
        await model.replaceDaemon()
        #expect(service.unregisterCalls == 1)
        #expect(service.registerCalls == 1)
        await hosts.local!.store.stop()
    }

    // MARK: Version mismatch (#77)

    /// This Mac's store, started, whose daemon has a live terminal: the hook declines, so it awaits the person.
    private func awaitingHosts(replacer: FakeReplacer) -> HostsStore {
        let hosts = HostScopeFixtures.hosts(
            local: MismatchConnector(details: Self.details(protocol: ProtocolVersion.current - 1, terminals: 1)),
            onLocalVersionMismatch: AppModel.versionMismatchHook(replacer: replacer)
        )
        hosts.local!.store.start()
        return hosts
    }

    @Test func aConfirmedReplaceRestartsWhileTheMismatchAwaitsThePerson() async {
        let replacer = FakeReplacer()
        let hosts = awaitingHosts(replacer: replacer)
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts, replacer: replacer)
        #expect(await HostScopeFixtures.eventually { hosts.local!.store.awaitingReplace })
        await model.replaceDaemon()
        #expect(replacer.restarts == 1)
        #expect(!model.isReplacing)
        await hosts.local!.store.stop()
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
        hosts.local!.store.start()
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts, replacer: replacer)
        #expect(await HostScopeFixtures.eventually { hosts.local!.store.mismatchPersists })
        #expect(replacer.restarts == 1)
        await model.replaceDaemon()
        #expect(replacer.restarts == 2)
        // The person acted: the store starts a new streak at once, so the hook is asked again under the same policy
        // (it replaces the idle older daemon once more) and, as it still differs, the mismatch persists again.
        #expect(await HostScopeFixtures.eventually { replacer.restarts == 3 && hosts.local!.store.mismatchPersists })
        #expect(replacer.restarts == 3)
        await hosts.local!.store.stop()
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
        hosts.local!.store.start()
        let model = AppModel(options: HostScopeFixtures.options(), hosts: hosts, replacer: replacer)
        #expect(await HostScopeFixtures.eventually { hosts.local!.store.awaitingReplace })
        await model.replaceDaemon()
        #expect(replaced.value)
        #expect(!model.isReplacing)
        #expect(await HostScopeFixtures.eventually { hosts.local!.store.connection == .connected(daemonVersion: "test-here") })
        #expect(!hosts.local!.store.awaitingReplace)
        #expect(hosts.local!.store.mismatch == nil)
        await hosts.local!.store.stop()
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
        #expect(await HostScopeFixtures.eventually { hosts.local!.store.awaitingReplace })
        await hosts.local!.store.stop()
        #expect(!hosts.local!.store.awaitingReplace)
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
        let store = hosts.local!.store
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
        let store = hosts.local!.store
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
        let store = hosts.local!.store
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

    @Test func registeredDefaultsIncludeTheTerminalFont() {
        let defaults = PercolatorApp.registeredDefaults
        #expect(defaults[TerminalFontSetting.familyKey] as? String == "")
        #expect(defaults[TerminalFontSetting.sizeKey] as? Double == TerminalFontSetting.defaultSize)
    }

    @Test func registeredDefaultsOpenLinksInTheSessionBrowser() {
        #expect(PercolatorApp.registeredDefaults[LinkOpenMode.storageKey] as? String == LinkOpenMode.sessionBrowser.rawValue)
    }
}
