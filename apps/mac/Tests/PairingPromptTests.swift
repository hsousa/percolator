import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

/// A daemon link the test drives: it answers `device.list`/`remote.status` like a daemon with nothing pending, the
/// pairing requests per `pairingAnswer`, and sends whatever events the test yields.
final class PairingLink: DaemonLink, Sendable {
    let welcome: Welcome
    let events: AsyncStream<SequencedEvent>
    private let continuation: AsyncStream<SequencedEvent>.Continuation
    private let state = Mutex<(seq: UInt64, answer: Response, requests: [Request])>((0, .accepted, []))

    init(projects: [Project] = [], sessions: [Session] = []) {
        welcome = Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "mac"),
            snapshot: Snapshot(projects: projects, sessions: sessions), seq: 0
        )
        (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
    }

    var requests: [Request] { state.withLock { $0.requests } }

    /// What `pairing.approve`/`pairing.deny` answer from now on.
    func answerPairing(_ response: Response) { state.withLock { $0.answer = response } }

    func send(_ event: Event) {
        let seq = state.withLock { state -> UInt64 in
            state.seq += 1
            return state.seq
        }
        continuation.yield(SequencedEvent(seq: seq, event: event))
    }

    func request(_ request: Request) async throws -> Response {
        state.withLock { $0.requests.append(request) }
        switch request {
        case .deviceList: return .devices([])
        case .remoteStatus: return .remoteStatus(RemoteStatus(enabled: true, listening: [], connections: 0))
        case .pairingApprove, .pairingDeny: return state.withLock { $0.answer }
        default: return .accepted
        }
    }

    func close() async { continuation.finish() }
}

/// Hands out `link` once; every later connect fails (a daemon that went away).
final class OnceConnector: DaemonConnecting, Sendable {
    private let link: Mutex<PairingLink?>
    init(_ link: PairingLink) { self.link = Mutex(link) }

    func connect() async throws -> any DaemonLink {
        guard let link = link.withLock({ value -> PairingLink? in defer { value = nil }; return value }) else {
            throw ClientError.connectionClosed
        }
        return link
    }
}

enum PairingFixtures {
    static let expires = Date(timeIntervalSince1970: 1_000)
    static let first = PairingInfo(id: "p1", code: "123456", deviceName: "iPhone", expiresAt: expires)
    static let second = PairingInfo(id: "p2", code: "654321", deviceName: "iPad", expiresAt: expires)
    static let failure = ProtocolError(code: .notFound, message: "no such pairing")
}

// MARK: - Prompt state (which pairing is shown, and in which window)

@MainActor @Suite(.timeLimit(.minutes(1))) struct PairingPromptStateTests {
    typealias P = PairingFixtures

    @Test func thePromptFollowsThePendingPairing() {
        let state = PairingPromptState()
        #expect(state.visible(nil) == nil)
        #expect(state.visible(P.first) == P.first)
    }

    @Test func aDismissedPairingStaysHiddenAndANewOneShows() {
        var state = PairingPromptState()
        state.dismiss(P.first.id)
        #expect(state.visible(P.first) == nil)
        #expect(state.visible(P.second) == P.second)
    }

    @Test func aDecidedPairingNeverShowsAgainEvenWhenReopened() {
        var state = PairingPromptState()
        state.decide(P.first.id)
        state.reopen(P.first.id)
        #expect(state.visible(P.first) == nil)
    }

    @Test func reopeningADismissedPairingShowsItAgain() {
        var state = PairingPromptState()
        state.dismiss(P.first.id)
        state.reopen(P.first.id)
        #expect(state.visible(P.first) == P.first)
    }

    @Test func onlyOneWindowEverShowsThePrompt() {
        var state = PairingPromptState()
        let one = UUID(), two = UUID()
        state.windowChanged(one, active: true)
        state.windowChanged(two, active: false)
        #expect(state.prompt(P.first, for: one) == P.first)
        #expect(state.prompt(P.first, for: two) == nil)
    }

    @Test func thePromptMovesToTheWindowThatBecomesActive() {
        var state = PairingPromptState()
        let one = UUID(), two = UUID()
        state.windowChanged(one, active: true)
        state.windowChanged(two, active: true)
        state.windowChanged(one, active: false)
        #expect(state.prompt(P.first, for: two) == P.first)
        #expect(state.prompt(P.first, for: one) == nil)
    }

    @Test func aWindowThatIsNotActiveTakesThePromptOnlyWhenNoWindowHasIt() {
        var state = PairingPromptState()
        let one = UUID(), two = UUID()
        state.windowChanged(one, active: false)
        state.windowChanged(two, active: false)
        #expect(state.prompt(P.first, for: one) == P.first)
        #expect(state.prompt(P.first, for: two) == nil)
    }

    @Test func closingTheWindowShowingThePromptHandsItToAnotherWindow() {
        var state = PairingPromptState()
        let one = UUID(), two = UUID()
        state.windowChanged(one, active: false)
        state.windowChanged(two, active: true)
        state.windowClosed(two)
        #expect(state.prompt(P.first, for: one) == P.first)
        state.windowClosed(one)
        #expect(state.owner == nil)
    }

    @Test func aWindowShowingSomethingElseNeverGetsThePrompt() {
        var state = PairingPromptState()
        let busy = UUID(), free = UUID()
        state.windowChanged(free, active: false)
        state.windowChanged(busy, active: true, canPresent: false)
        // The active window has another sheet up: the free window shows the prompt.
        #expect(state.prompt(P.first, for: busy) == nil)
        #expect(state.prompt(P.first, for: free) == P.first)
    }

    @Test func theOwnerGettingBusyHandsThePromptOnOrToNoWindow() {
        var state = PairingPromptState()
        let one = UUID(), two = UUID()
        state.windowChanged(one, active: true)
        state.windowChanged(two, active: false)
        state.windowChanged(one, active: true, canPresent: false)
        #expect(state.owner == two)
        state.windowChanged(two, active: false, canPresent: false)
        #expect(state.owner == nil)
        // Free again: the active window takes it back.
        state.windowChanged(one, active: true, canPresent: true)
        #expect(state.owner == one)
    }

    @Test func aPromptThatCantBeSeenNeedsANotification() {
        var state = PairingPromptState()
        // No window at all (only Settings, or the app open with no window), even with the app active.
        #expect(state.needsNotification(P.first, appActive: true))
        let window = UUID()
        state.windowChanged(window, active: true)
        #expect(!state.needsNotification(P.first, appActive: true))
        // In the background.
        #expect(state.needsNotification(P.first, appActive: false))
        // The only window is busy with another sheet, alert or dialog.
        state.windowChanged(window, active: true, canPresent: false)
        #expect(state.needsNotification(P.first, appActive: true))
        // A window shows it, but not the active one (another window, or Settings, is in front).
        let other = UUID()
        state.windowChanged(other, active: false)
        #expect(state.owner == other)
        #expect(state.needsNotification(P.first, appActive: true))
    }

    @Test func aPromptNotShownForAReasonNeedsNoNotification() {
        var state = PairingPromptState()
        #expect(!state.needsNotification(nil, appActive: false))
        state.dismiss(P.first.id)
        state.decide(P.second.id)
        #expect(!state.needsNotification(P.first, appActive: false))
        #expect(!state.needsNotification(P.second, appActive: false))
    }

    @Test func aLapsedPairingNeverShowsAgain() {
        var state = PairingPromptState()
        state.lapse(P.first.id)
        state.reopen(P.first.id)
        #expect(state.visible(P.first) == nil)
        #expect(state.visible(P.second) == P.second)
    }
}

// MARK: - The window's one sheet

@MainActor @Suite(.timeLimit(.minutes(1))) struct WindowSheetTests {
    static let project = ProjectID(host: HostID(rawValue: "mac"), local: "p")
    static let review = SceneModel.TrustReview(
        status: ProjectTrustStatus(projectID: project, state: .untrusted, hash: "h", items: [])
    )

    @Test func thePairingPromptComesFirstAndTheOthersWait() {
        let scene = SceneModel()
        scene.trustReview = Self.review
        scene.showsAddHost = true
        #expect(scene.sheet(pairing: true) == .pairing)
        // Once the prompt goes, the queued trust review shows, then Add Host.
        #expect(scene.sheet(pairing: false) == .trustReview)
        scene.trustReview = nil
        #expect(scene.sheet(pairing: false) == .addHost)
        scene.showsAddHost = false
        #expect(scene.sheet(pairing: false) == nil)
    }

    /// #805: the Reclaim sheet waits behind a trust review, keeps the pairing prompt away and goes with its project or host.
    @Test func theReclaimSheetQueuesBlocksThePromptAndGoesWithItsProject() {
        let scene = SceneModel()
        let store = DaemonStore(connector: HostScopeFixtures.NeverConnects())
        scene.diskReclaim = DiskReclaimModel(projectID: Self.project, store: store, titles: [:], onReclaimed: {})
        scene.trustReview = Self.review
        #expect(scene.sheet(pairing: false) == .trustReview)
        scene.trustReview = nil
        #expect(scene.sheet(pairing: false) == .diskReclaim)
        #expect(!scene.canPresentPairing(showingPairing: false))
        // A provider-loss alert or invitation waits for it (they check only `hasOtherPresentation`).
        #expect(scene.hasOtherPresentation)
        let project = Project(id: Self.project, name: "p", path: "/p", isGitRepository: true)
        scene.projectsChanged([project], sessions: [])
        #expect(scene.diskReclaim != nil)
        scene.projectsChanged([], sessions: [])
        #expect(scene.diskReclaim == nil && scene.sheet(pairing: false) == nil)
    }

    /// #1730: the Cleanup Rules sheet, like the Reclaim one.
    @Test func theCleanupRulesSheetQueuesBlocksThePromptAndGoesWithItsProject() {
        let scene = SceneModel()
        let project = Project(id: Self.project, name: "p", path: "/p", isGitRepository: true)
        scene.cleanupRules = CleanupRulesModel(project: project, store: DaemonStore(connector: HostScopeFixtures.NeverConnects()))
        scene.trustReview = Self.review
        #expect(scene.sheet(pairing: false) == .trustReview)
        scene.trustReview = nil
        #expect(scene.sheet(pairing: false) == .cleanupRules)
        #expect(!scene.canPresentPairing(showingPairing: false) && scene.hasOtherPresentation)
        scene.projectsChanged([project], sessions: [])
        #expect(scene.cleanupRules != nil)
        scene.projectsChanged([], sessions: [])
        #expect(scene.cleanupRules == nil && scene.sheet(pairing: false) == nil)
    }

    /// #1175: the Save a Copy sheet keeps the pairing prompt away and goes with its session.
    @Test func theSaveCopySheetBlocksThePromptAndGoesWithItsSession() {
        let scene = SceneModel()
        let project = Project(id: Self.project, name: "p", path: "/p", isGitRepository: true)
        let session = Session(
            id: SessionID(host: Self.project.host, local: "s"), projectID: Self.project, name: "s", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        let model = SaveCopyModel(sourcePath: "a.txt", list: { _ in FileListing(entries: []) }, save: { _, _ in })
        scene.saveCopy = SceneModel.SaveCopyRequest(session: session.id, model: model)
        #expect(scene.sheet(pairing: false) == .saveCopy)
        #expect(!scene.canPresentPairing(showingPairing: false))
        #expect(scene.hasOtherPresentation)
        scene.projectsChanged([project], sessions: [session])
        #expect(scene.saveCopy != nil)
        scene.projectsChanged([project], sessions: [])
        #expect(scene.saveCopy == nil && scene.sheet(pairing: false) == nil)
    }

    /// #1568: a panel tab's settings sheet keeps the pairing prompt away and goes with its session.
    @Test func thePanelSettingsSheetBlocksThePromptAndGoesWithItsSession() async {
        let scene = SceneModel()
        let project = Project(id: Self.project, name: "p", path: "/p", isGitRepository: true)
        var session = Session(
            id: SessionID(host: Self.project.host, local: "s"), projectID: Self.project, name: "s", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        let tab = PanelTab(id: PanelTabID(host: Self.project.host, local: "t"), panel: "prs")
        session.panelTabs = [tab]
        let store = DaemonStore(connector: OnceConnector(PairingLink(projects: [project], sessions: [session])))
        store.start()
        #expect(await waitFor { store.session(session.id) != nil })
        scene.panelSettings = PanelSettingsSheetModel(store: store, key: PanelTabKey(session: session.id, tab: tab.id))
        #expect(scene.sheet(pairing: false) == .panelSettings)
        #expect(!scene.canPresentPairing(showingPairing: false) && scene.hasOtherPresentation)
        scene.projectsChanged([project], sessions: [session])
        #expect(scene.panelSettings != nil)
        scene.projectsChanged([project], sessions: [])
        #expect(scene.panelSettings == nil && scene.sheet(pairing: false) == nil)
        await store.stop()
    }

    /// #1430: a panel's Compare sheet and Reset to Bundled question keep the prompt away and go with the host.
    @Test func thePanelCompareSheetAndResetQuestionBlockThePromptAndGoWithTheHost() {
        let scene = SceneModel()
        let model = PanelCompareModel(panel: "prs", compare: { PanelComparison(panel: "prs", version: "v", files: []) }, keep: { _ in })
        scene.panelCompare = model
        #expect(scene.sheet(pairing: false) == .panelCompare && scene.hasOtherPresentation)
        #expect(!scene.canPresentPairing(showingPairing: false))
        scene.panelCompare = nil
        scene.confirmingPanelReset = "prs"
        #expect(scene.hasOtherPresentation && !scene.canPresentPairing(showingPairing: false))
        scene.panelCompare = model
        scene.selectHost(.remote("studio"))
        #expect(scene.panelCompare == nil && scene.confirmingPanelReset == nil)
    }

    @Test func aWindowShowingAnotherSheetCantPresentThePrompt() {
        let scene = SceneModel()
        #expect(scene.canPresentPairing(showingPairing: false))
        scene.showsAddHost = true
        #expect(!scene.canPresentPairing(showingPairing: false))
        scene.showsAddHost = false
        scene.trustReview = Self.review
        #expect(!scene.canPresentPairing(showingPairing: false))
    }

    @Test func alertsDialogsAndOtherSheetsKeepThePromptAway() {
        let scene = SceneModel()
        scene.errorMessage = "boom"
        #expect(!scene.canPresentPairing(showingPairing: false))
        scene.errorMessage = nil
        scene.confirmingAccountSwitch = SceneModel.AccountSwitch(
            sessionID: SessionID(host: HostID(rawValue: "mac"), local: "s"), agentID: AgentID(host: HostID(rawValue: "mac"), local: "a"), accountID: nil,
            accountName: "System")
        #expect(!scene.canPresentPairing(showingPairing: false))
        scene.confirmingAccountSwitch = nil
        scene.setPresenting("sidebar-folder-picker", true)
        #expect(!scene.canPresentPairing(showingPairing: false))
        scene.setPresenting("sidebar-folder-picker", false)
        #expect(scene.canPresentPairing(showingPairing: false))
    }

    @Test func aWindowShowingThePromptKeepsIt() {
        let scene = SceneModel()
        // Add Host asked for from the menu while the prompt is up: it waits, the prompt stays.
        scene.showsAddHost = true
        #expect(scene.canPresentPairing(showingPairing: true))
        scene.setPresenting("host-state-remove", true)
        #expect(scene.canPresentPairing(showingPairing: true))
    }
}

// MARK: - The sheet's model

@MainActor @Suite(.timeLimit(.minutes(1))) struct PairingPromptModelTests {
    typealias P = PairingFixtures

    @MainActor final class Rig {
        var connected = true
        var approved: [String] = []
        var denied: [String] = []
        var decided: [String] = []
        var failure: (any Error)?
        /// The model's clock: a minute before the fixtures' expiry.
        var clock = P.expires.addingTimeInterval(-60)

        /// `shown`: the sheet appeared long enough ago that the buttons are armed.
        func model(_ info: PairingInfo = P.first, shown: Bool = true) -> PairingPromptModel {
            let model = make(info)
            if shown { model.markShown(at: clock.addingTimeInterval(-PairingPromptModel.armDelay)) }
            return model
        }

        private func make(_ info: PairingInfo) -> PairingPromptModel {
            PairingPromptModel(
                info: info,
                isConnected: { [unowned self] in connected },
                approve: { [unowned self] id in
                    if let failure { throw failure }
                    approved.append(id)
                },
                deny: { [unowned self] id in
                    if let failure { throw failure }
                    denied.append(id)
                },
                decided: { [unowned self] id in decided.append(id) },
                now: { [unowned self] in clock }
            )
        }
    }

    @Test func theButtonsArmOnlyASecondAfterTheSheetAppears() async {
        let rig = Rig()
        let model = rig.model(shown: false)
        // Not shown yet: nothing works, Return included.
        #expect(!model.isArmed(now: rig.clock))
        #expect(!model.canAct(now: rig.clock))
        model.markShown()
        #expect(model.shownAt == rig.clock)
        #expect(!model.canAct(now: rig.clock.addingTimeInterval(0.9)))
        await model.approve()
        #expect(rig.approved.isEmpty)
        #expect(model.canAct(now: rig.clock.addingTimeInterval(PairingPromptModel.armDelay)))
        rig.clock = rig.clock.addingTimeInterval(PairingPromptModel.armDelay)
        await model.approve()
        #expect(rig.approved == [P.first.id])
    }

    @Test func eachPresentationArmsAgain() {
        let rig = Rig()
        let model = rig.model()
        #expect(model.isArmed(now: rig.clock))
        // The prompt moved to another window.
        model.markShown()
        #expect(!model.isArmed(now: rig.clock))
    }

    @Test func thePromptLapsesOnceExpiredWhileThisMacIsDisconnected() {
        let rig = Rig()
        let model = rig.model()
        #expect(!model.hasLapsed(now: P.expires))
        rig.connected = false
        #expect(!model.hasLapsed(now: P.expires.addingTimeInterval(-1)))
        #expect(model.hasLapsed(now: P.expires))
    }

    @Test func approvingApprovesThatPairingAndMarksItDecided() async {
        let rig = Rig()
        let model = rig.model()
        await model.approve()
        #expect(rig.approved == [P.first.id])
        #expect(rig.decided == [P.first.id])
        #expect(model.errorMessage == nil)
        #expect(!model.isWorking)
    }

    @Test func aFailedApproveShowsWhyAndKeepsThePrompt() async {
        let rig = Rig()
        rig.failure = P.failure
        let model = rig.model()
        await model.approve()
        #expect(rig.decided.isEmpty)
        #expect(model.errorMessage == ErrorMessage.text(for: P.failure))
        #expect(!model.isWorking)
        #expect(model.canAct(now: P.expires.addingTimeInterval(-10)))
    }

    @Test func aFailedDenyShowsWhyAndASuccessfulRetryClearsIt() async {
        let rig = Rig()
        rig.failure = P.failure
        let model = rig.model()
        await model.deny()
        #expect(model.errorMessage != nil)
        #expect(rig.decided.isEmpty)
        rig.failure = nil
        await model.deny()
        #expect(model.errorMessage == nil)
        #expect(rig.denied == [P.first.id])
        #expect(rig.decided == [P.first.id])
    }

    @Test func actionsAreOffWhileThisMacIsDisconnected() async {
        let rig = Rig()
        rig.connected = false
        let model = rig.model()
        #expect(!model.canAct(now: P.expires.addingTimeInterval(-10)))
        await model.approve()
        #expect(rig.approved.isEmpty)
    }

    @Test func actionsAreOffOnceThePairingExpired() async {
        let rig = Rig()
        let model = rig.model()
        #expect(model.canAct(now: P.expires.addingTimeInterval(-1)))
        #expect(!model.canAct(now: P.expires))
    }

    @Test func theCountdownShowsMinutesAndSecondsLeft() {
        #expect(PairingPromptModel.countdown(until: P.expires, now: P.expires.addingTimeInterval(-83)) == "Expires in 1:23")
        #expect(PairingPromptModel.countdown(until: P.expires, now: P.expires.addingTimeInterval(-0.4)) == "Expires in 0:01")
        #expect(PairingPromptModel.countdown(until: P.expires, now: P.expires) == "Expired")
    }

    @Test func theTitleNamesTheDeviceOrSaysADevice() {
        #expect(PairingPromptModel.title(for: P.first) == "iPhone wants to pair")
        let unnamed = PairingInfo(id: "x", code: "000000", deviceName: nil, expiresAt: P.expires)
        #expect(PairingPromptModel.title(for: unnamed) == "A device wants to pair")
    }
}

// MARK: - Notifications

@MainActor @Suite(.timeLimit(.minutes(1))) struct PairingNotifierTests {
    typealias P = PairingFixtures

    @MainActor final class Rig {
        let center = FakeCenter()
        lazy var notifier = PairingNotifier(center: center)
    }

    @Test func aPairingWhosePromptCantBeSeenIsPostedOnce() async {
        let rig = Rig()
        await rig.notifier.update(P.first, notify: true)
        await rig.notifier.update(P.first, notify: true)
        #expect(rig.center.pairings == [PairingNotificationContent.make(from: P.first)])
    }

    @Test func nothingIsPostedWhileThePromptIsOnScreenButOnceItCantBe() async {
        let rig = Rig()
        await rig.notifier.update(P.first, notify: false)
        #expect(rig.center.pairings.isEmpty)
        // Every window got busy, or the app went to the background without the prompt being answered.
        await rig.notifier.update(P.first, notify: true)
        #expect(rig.center.pairings.map(\.id) == [P.first.id])
        // On screen again: the notification stays until the pairing is resolved.
        await rig.notifier.update(P.first, notify: false)
        #expect(rig.center.removedPairings.isEmpty)
        await rig.notifier.update(nil, notify: false)
        #expect(rig.center.removedPairings == [P.first.id])
    }

    @Test func aResolvedPairingsNotificationIsRemoved() async {
        let rig = Rig()
        await rig.notifier.update(P.first, notify: true)
        await rig.notifier.update(nil, notify: false)
        #expect(rig.center.removedPairings == [P.first.id])
        // Gone, and the same pairing coming back (a stale status) is not news again.
        await rig.notifier.update(P.first, notify: true)
        #expect(rig.center.pairings.count == 1)
    }

    @Test func aNewPairingReplacesThePreviousNotification() async {
        let rig = Rig()
        await rig.notifier.update(P.first, notify: true)
        await rig.notifier.update(P.second, notify: true)
        #expect(rig.center.removedPairings == [P.first.id])
        #expect(rig.center.pairings.map(\.id) == [P.first.id, P.second.id])
    }

    @Test func theContentNamesTheDeviceAndCodeAndIsKeyedByPairing() {
        let content = PairingNotificationContent.make(from: P.first)
        #expect(content.title == "Device pairing request")
        #expect(content.body == "iPhone wants to connect. Code 123456.")
        #expect(content.identifier == "pairing-p1")
        #expect(PairingNotificationContent.make(from: P.second).identifier != content.identifier)
        let unnamed = PairingInfo(id: "x", code: "000000", deviceName: nil, expiresAt: P.expires)
        #expect(PairingNotificationContent.make(from: unnamed).body == "A device wants to connect. Code 000000.")
    }
}

// MARK: - AppModel, against This Mac's store

@MainActor @Suite(.timeLimit(.minutes(1))) struct AppModelPairingTests {
    typealias F = HostScopeFixtures
    typealias P = PairingFixtures

    @MainActor final class Recorder {
        var values: [PairingInfo?] = []
    }

    /// An app whose This Mac store is connected over `link`, with the connect-time remote refresh done.
    private func connected() async -> (AppModel, PairingLink) {
        let link = PairingLink()
        let model = AppModel(options: F.options(), hosts: F.hosts(local: OnceConnector(link)))
        model.store.start()
        #expect(await F.eventually { model.store.remoteStatus != nil })
        return (model, link)
    }

    @Test func thePromptAndItsModelFollowThisMacsPendingPairing() async {
        let (model, link) = await connected()
        #expect(model.pairingPrompt == nil)
        link.send(.pairingRequested(P.first))
        #expect(await F.eventually { model.pairingModel?.info == P.first })
        #expect(model.pairingPrompt == P.first)
        await model.hosts.stopAll()
    }

    @Test func thePromptGoesWhenThePairingIsResolvedElsewhere() async {
        let (model, link) = await connected()
        link.send(.pairingRequested(P.first))
        #expect(await F.eventually { model.pairingModel != nil })
        link.send(.pairingResult(PairingResult(id: P.first.id, outcome: .approved)))
        #expect(await F.eventually { model.pairingPrompt == nil && model.pairingModel == nil })
        await model.hosts.stopAll()
    }

    @Test func thePromptGoesWhenThePairingExpiresWhileShown() async {
        let (model, link) = await connected()
        let window = UUID()
        model.pairingWindowChanged(window, active: true)
        link.send(.pairingRequested(P.first))
        #expect(await F.eventually { model.pairingPrompt(for: window) != nil })
        link.send(.pairingResult(PairingResult(id: P.first.id, outcome: .expired)))
        #expect(await F.eventually { model.pairingPrompt(for: window) == nil })
        await model.hosts.stopAll()
    }

    @Test func aSecondPendingPairingReplacesTheFirstWithAFreshModel() async {
        let (model, link) = await connected()
        link.answerPairing(.failure(P.failure))
        link.send(.pairingRequested(P.first))
        #expect(await F.eventually { model.pairingModel?.info == P.first })
        model.pairingModel?.markShown(at: .distantPast)
        await model.pairingModel?.approve()
        #expect(model.pairingModel?.errorMessage != nil)
        link.send(.pairingRequested(P.second))
        #expect(await F.eventually { model.pairingModel?.info == P.second })
        #expect(model.pairingModel?.errorMessage == nil)
        #expect(model.pairingPrompt == P.second)
        await model.hosts.stopAll()
    }

    @Test func aFailedApproveKeepsThePromptWithTheDaemonsReason() async {
        let (model, link) = await connected()
        link.answerPairing(.failure(P.failure))
        link.send(.pairingRequested(P.first))
        #expect(await F.eventually { model.pairingModel != nil })
        model.pairingModel?.markShown(at: .distantPast)
        await model.pairingModel?.approve()
        #expect(model.pairingModel?.errorMessage == ErrorMessage.text(for: P.failure))
        #expect(model.pairingPrompt == P.first)
        await model.hosts.stopAll()
    }

    @Test func anApprovedPairingIsNeverPromptedAgain() async {
        let (model, link) = await connected()
        link.send(.pairingRequested(P.first))
        #expect(await F.eventually { model.pairingModel != nil })
        model.pairingModel?.markShown(at: .distantPast)
        await model.pairingModel?.approve()
        #expect(link.requests.contains(.pairingApprove(id: P.first.id)))
        #expect(model.pairingPrompt == nil)
        // A late notice for the same pairing (it raced the approval) doesn't bring the prompt back.
        link.send(.pairingRequested(P.first))
        #expect(await F.eventually { model.store.pendingPairing == P.first })
        #expect(model.pairingPrompt == nil)
        await model.hosts.stopAll()
    }

    @Test func aDismissedPairingHidesUntilANewOneOrItsNotificationIsClicked() async {
        let (model, link) = await connected()
        link.send(.pairingRequested(P.first))
        #expect(await F.eventually { model.pairingPrompt != nil })
        model.dismissPairing(P.first.id)
        #expect(model.pairingPrompt == nil)
        model.reopenPairing(P.first.id)
        #expect(model.pairingPrompt == P.first)
        model.dismissPairing(P.first.id)
        link.send(.pairingRequested(P.second))
        #expect(await F.eventually { model.pairingPrompt == P.second })
        await model.hosts.stopAll()
    }

    @Test func actionsAreOffOnceThisMacDisconnects() async {
        let (model, link) = await connected()
        link.send(.pairingRequested(P.first))
        #expect(await F.eventually { model.pairingModel != nil })
        let beforeExpiry = P.expires.addingTimeInterval(-10)
        model.pairingModel?.markShown(at: .distantPast)
        #expect(model.pairingModel?.canAct(now: beforeExpiry) == true)
        await link.close()
        #expect(await F.eventually {
            if case .connected = model.store.connection { return false } else { return true }
        })
        #expect(model.pairingModel?.canAct(now: beforeExpiry) == false)
        // Still pending in the store until a welcome; once past its expiry the sheet reports it lapsed and it goes.
        #expect(model.pairingModel?.hasLapsed(now: beforeExpiry) == false)
        #expect(model.pairingModel?.hasLapsed(now: P.expires) == true)
        model.pairingLapsed(P.first.id)
        #expect(model.pairingPrompt == nil)
        await model.hosts.stopAll()
    }

    @Test func aNotificationClickReopensThePromptThenBringsAWindowForward() async {
        let (model, link) = await connected()
        link.send(.pairingRequested(P.first))
        #expect(await F.eventually { model.pairingPrompt != nil })
        model.dismissPairing(P.first.id)
        let shown = Recorder()
        model.bringForward = { [unowned model] in shown.values.append(model.pairingPrompt) }
        model.showPairingPrompt(P.first.id)
        #expect(shown.values == [P.first])
        await model.hosts.stopAll()
    }

    @Test func aPairingIsNotifiedOnlyWhenNoWindowCanShowItsPrompt() async {
        let (model, link) = await connected()
        let center = FakeCenter()
        model.pairingNotifier.useCenter(center)
        model.isAppActive = { true }
        let window = UUID()
        model.pairingWindowChanged(window, active: true)
        link.send(.pairingRequested(P.first))
        #expect(await F.eventually { model.pairingPrompt(for: window) != nil })
        #expect(center.pairings.isEmpty)
        // The window can't show it (say an alert came up first): the prompt has nowhere to go, so it is posted.
        model.pairingWindowChanged(window, active: true, canPresent: false)
        #expect(await F.eventually { center.pairings.map(\.id) == [P.first.id] })
        link.send(.pairingResult(PairingResult(id: P.first.id, outcome: .denied)))
        #expect(await F.eventually { center.removedPairings == [P.first.id] })
        await model.hosts.stopAll()
    }

    @Test func aPairingWhileTheAppIsInTheBackgroundIsNotified() async {
        let (model, link) = await connected()
        let center = FakeCenter()
        model.pairingNotifier.useCenter(center)
        model.isAppActive = { false }
        model.pairingWindowChanged(UUID(), active: false)
        link.send(.pairingRequested(P.first))
        #expect(await F.eventually { center.pairings.map(\.id) == [P.first.id] })
        await model.hosts.stopAll()
    }

    @Test func aRemoteHostsWindowStillShowsThisMacsPrompt() async {
        let (model, link) = await connected()
        let window = UUID()
        // The prompt is keyed on the window, not on the host it shows.
        model.pairingWindowChanged(window, active: true)
        link.send(.pairingRequested(P.first))
        #expect(await F.eventually { model.pairingPrompt(for: window)?.info == P.first })
        await model.hosts.stopAll()
    }
}
