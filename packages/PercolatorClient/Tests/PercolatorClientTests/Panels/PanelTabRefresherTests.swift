import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The panel tab menu's Refresh (#1539) on tabs shown or not: it shows as the person's run until its end, and costs no
/// other tab its state.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelTabRefresherTests {
    typealias FakeSource = PanelTabModelTests.FakeSource

    private static let key = PanelTabModelTests.key

    private static func view(at seconds: TimeInterval = 1, running: Bool = false) throws -> PanelView {
        PanelTabModelTests.view(try PanelTabModelTests.listTree(), at: seconds, running: running)
    }

    private static func key(_ id: Int) -> PanelTabKey {
        PanelTabKey(session: key.session, tab: PanelTabID(host: key.tab.host, local: "other\(id)"))
    }

    /// Two warm models at most.
    private func rig(_ source: FakeSource) -> (PanelTabModelRegistry, PanelTabRefresher) {
        let tabs = PanelTabModelRegistry(warmCapacity: 2) { PanelTabModel(key: $0, source: source, clock: ManualClock()) }
        return (tabs, PanelTabRefresher(tabs: tabs))
    }

    /// The first view is only what the run starts from: it doesn't end it. The model is held until the run's end.
    @Test func aTabNeverOpenedShowsItsRunUntilItsEnd() async throws {
        let source = FakeSource()
        source.answer = .success(try Self.view())
        let (tabs, refresher) = rig(source)
        try await refresher.refresh(Self.key)
        #expect(source.refreshes == 1)
        let model = try #require(tabs.existing(Self.key))
        #expect(tabs.isHeld(Self.key))
        await waitUntil { source.streams == 1 && source.viewRequests == 2 && model.phase == .live }
        source.emit(try Self.view(running: true))
        await waitUntil { model.isLoading }
        source.emit(try Self.view(at: 2))
        await waitUntil { !model.isLoading && !tabs.isHeld(Self.key) }
        tabs.stopWarm()
    }

    /// Asking for the view of a tab that never ran runs it (the daemon answers before that run starts): a refresh on top
    /// would only kill and restart it.
    @Test func aTabThatNeverRanIsOnlyRunOnce() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(nil))
        let (tabs, refresher) = rig(source)
        try await refresher.refresh(Self.key)
        #expect(source.refreshes == 0)
        #expect(tabs.existing(Self.key)?.isLoading == true)
        refresher.stop()
        await waitUntil { !tabs.isHeld(Self.key) }
        tabs.stopWarm()
    }

    /// An open tab whose first run hangs: Refresh restarts it.
    @Test func anOpenTabsFirstRunIsRestarted() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(nil, running: true))
        let (tabs, refresher) = rig(source)
        let model = tabs.acquire(Self.key)
        await waitUntil { model.phase == .live }
        try await refresher.refresh(Self.key)
        #expect(source.refreshes == 1)
        refresher.stop()
        await waitUntil { tabs.useCount(of: Self.key) == 1 }
        tabs.release(Self.key)
        tabs.stopWarm()
    }

    @Test func aRefusalThrowsAndLetsGo() async throws {
        let source = FakeSource()
        let refusal = ProtocolError(code: .internalError, message: "no")
        source.answer = .success(try Self.view())
        source.refreshResult = .failure(refusal)
        let (tabs, refresher) = rig(source)
        await #expect(throws: refusal) { try await refresher.refresh(Self.key) }
        #expect(!tabs.isHeld(Self.key))
        #expect(tabs.existing(Self.key)?.actionError == nil, "the caller says it")
        #expect(tabs.existing(Self.key)?.isLoading != true)
        tabs.stopWarm()
    }

    /// A tab closed while its run goes gets no more views: it is let go all the same.
    @Test func aTabClosedWhileItsRunGoesIsLetGo() async throws {
        let source = FakeSource()
        source.answer = .success(try Self.view())
        var session = Session(
            id: Self.key.session, projectID: ProjectID(host: Self.key.tab.host, local: "p"), name: "main", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
        session.panelTabs = [PanelTab(id: Self.key.tab, panel: "p")]
        source.sessions[session.id] = session
        let (tabs, refresher) = rig(source)
        try await refresher.refresh(Self.key)
        #expect(tabs.isHeld(Self.key))
        source.sessions[session.id]?.panelTabs = []
        await waitUntil { !tabs.isHeld(Self.key) }
        tabs.stopWarm()
    }

    /// More refreshes than warm places: every run keeps showing, and the warm tabs keep what the person left in them.
    @Test func refreshesNeverPushOutAWarmTabNorEachOther() async throws {
        let source = FakeSource()
        source.answer = .success(try Self.view())
        let (tabs, refresher) = rig(source)
        let warm = [Self.key(1), Self.key(2)]
        for key in warm { _ = tabs.acquire(key) }
        for key in warm { tabs.release(key) }
        let hidden = (3...6).map(Self.key)
        for key in hidden { try await refresher.refresh(key) }
        #expect(hidden.allSatisfy(tabs.isHeld))
        #expect(tabs.warmKeys == warm)
        refresher.stop()
        await waitUntil { !hidden.contains(where: tabs.isHeld) }
        #expect(tabs.warmKeys == warm, "no room: the refreshed ones stop")
        tabs.stopWarm()
    }
}
