import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

private enum SimulatorOpeningFixture {
    static let host = HostID(rawValue: "h")
    static let tab = SimulatorTabID(host: host, local: "sim-1")
    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main",
        workspace: .root, status: .idle, agents: [],
        createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
    )
    static let project = Project(id: session.projectID, name: "demo", path: "/tmp/demo", isGitRepository: true)
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorOpeningTests {
    static let host = SimulatorOpeningFixture.host
    static let tab = SimulatorOpeningFixture.tab
    static let session = SimulatorOpeningFixture.session

    /// Answers `simulator.openTab` with `tab` (or `refusal`) and records the simulator requests.
    private final class SimulatorLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events = AsyncStream<SequencedEvent>.makeStream().stream
        private let refusal: ProtocolError?
        private let sent = Mutex<[Request]>([])
        var requests: [Request] { sent.withLock { $0 } }

        init(refusal: ProtocolError? = nil, session: Session = SimulatorOpeningFixture.session) {
            self.refusal = refusal
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: SimulatorOpeningFixture.host,
                snapshot: Snapshot(projects: [SimulatorOpeningFixture.project], sessions: [session]), seq: 0
            )
        }

        func request(_ request: Request) async throws -> Response {
            switch request {
            case .simulatorOpenTab, .simulatorSetTabDevice:
                sent.withLock { $0.append(request) }
                if let refusal { return .failure(refusal) }
                if case .simulatorOpenTab = request { return .simulatorTab(SimulatorOpeningFixture.tab) }
                return .accepted
            default:
                return .accepted
            }
        }

        func close() async {}
    }

    private final class SingleLinkConnector: DaemonConnecting, Sendable {
        let link: any DaemonLink
        init(_ link: any DaemonLink) { self.link = link }
        func connect() async throws -> any DaemonLink { link }
    }

    private static func connectedStore(_ link: SimulatorLink) async -> DaemonStore {
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        _ = await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } }
        return store
    }

    @Test func openingASimulatorAsksTheDaemonThenSelectsAndFocusesItWhereItLands() async {
        let link = SimulatorLink()
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        let id = await WorkspaceActions(store: store, scene: scene).openSimulator(in: Self.session)
        #expect(id == Self.tab)
        #expect(link.requests == [.simulatorOpenTab(SimulatorOpenTabParams(sessionID: Self.session.id, udid: nil, region: nil))])
        // The daemon's default region is side; the remembered choice holds once the session event shows the tab there.
        var opened = Self.session
        opened.layout = SessionLayout(main: [], side: [.simulator(Self.tab)], sideCollapsed: false)
        opened.simulatorTabs = [PercolatorProtocol.SimulatorTab(id: Self.tab)]
        #expect(scene.state.selection(in: opened).side == .simulator(Self.tab))
        #expect(scene.state.focus(in: opened) == .simulator(Self.tab))
        #expect(scene.errorMessage == nil)
        await store.stop()
    }

    @Test func aRefusedOpenOrDeviceChangeShowsInTheWindowsAlert() async {
        let link = SimulatorLink(refusal: ProtocolError(code: .simulatorUnavailable, message: "No simulators on this host"))
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        let actions = WorkspaceActions(store: store, scene: scene)
        #expect(await actions.openSimulator(in: Self.session) == nil)
        #expect(scene.errorMessage != nil)
        scene.errorMessage = nil
        await actions.setSimulatorDevice(Self.tab, udid: "A", in: Self.session)
        #expect(scene.errorMessage != nil)
        await store.stop()
    }

    @Test func settingTheDeviceSendsTheTabsChoice() async {
        let link = SimulatorLink()
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        await WorkspaceActions(store: store, scene: scene).setSimulatorDevice(Self.tab, udid: "A", in: Self.session)
        #expect(link.requests == [.simulatorSetTabDevice(SimulatorTabDeviceParams(sessionID: Self.session.id, tabID: Self.tab, udid: "A"))])
        #expect(scene.errorMessage == nil)
        await store.stop()
    }

    @Test func theMenuItemIsOffWithoutASessionAndDoesNothing() async {
        let link = SimulatorLink()
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        let actions = SceneActions(scene: scene, store: store)
        #expect(!actions.hasSession)
        actions.newSimulatorTab()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(link.requests.isEmpty)
        scene.selectedSessionID = Self.session.id
        #expect(SceneActions(scene: scene, store: store).hasSession)
        SceneActions(scene: scene, store: store).newSimulatorTab()
        #expect(await HostScopeFixtures.eventually { link.requests.count == 1 })
        await store.stop()
    }

    /// The helper's Show in Session may arrive before the app is connected.
    @Test func aLinkedSimulatorTabIsSelectedOnceTheStoreHasIt() async {
        var session = Self.session
        session.layout = SessionLayout(main: [], side: [.simulator(Self.tab)], sideCollapsed: false)
        session.simulatorTabs = [PercolatorProtocol.SimulatorTab(id: Self.tab, udid: "ABC")]
        let store = DaemonStore(connector: SingleLinkConnector(SimulatorLink(session: session)))
        let scene = SceneModel()
        scene.selectedSessionID = session.id
        scene.showSimulatorTab(on: "abc", session: session.id, in: store)
        #expect(scene.state.focus(in: session) != .simulator(Self.tab))
        store.start()
        #expect(await HostScopeFixtures.eventually { scene.state.focus(in: session) == .simulator(Self.tab) })
        #expect(scene.state.selection(in: session).side == .simulator(Self.tab))
        await store.stop()
    }

    @Test func aSurfaceWithoutItsRecordIsClosed() {
        var session = Self.session
        #expect(Percolator_Dev.SimulatorTab.record(Self.tab, in: session) == nil)
        session.simulatorTabs = [PercolatorProtocol.SimulatorTab(id: SimulatorTabID(host: Self.host, local: "other"))]
        #expect(Percolator_Dev.SimulatorTab.record(Self.tab, in: session) == nil)
        session.simulatorTabs?.append(PercolatorProtocol.SimulatorTab(id: Self.tab, udid: "A"))
        #expect(Percolator_Dev.SimulatorTab.record(Self.tab, in: session)?.udid == "A")
    }
}
