import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import Percolator_Dev

/// Where a clicked link goes (#256): the pure decision over the session at click time.
@Suite(.timeLimit(.minutes(1))) struct LinkOpeningTests {
    static let host = HostID(rawValue: "h")
    static let tab = BrowserTabID(host: host, local: "b1")
    static let page = URL(string: "http://127.0.0.1:8080/docs")!

    /// A session showing one browser tab on `tabURL` in the (collapsed) side region.
    static func session(tabURL: String? = "http://127.0.0.1:8080/docs", placed: Bool = true, status: SessionStatus = .idle) -> Session {
        var session = Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main",
            workspace: .root, status: status, agents: [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        if let tabURL {
            session.browserTabs = [BrowserTab(id: tab, url: tabURL)]
            session.layout = SessionLayout(main: [.settings], side: placed ? [.browser(tab)] : [], sideCollapsed: true)
        } else {
            session.layout = SessionLayout(main: [.settings])
        }
        return session
    }

    private func decide(
        _ url: URL = page, stored: String? = LinkOpenMode.sessionBrowser.rawValue, commandDown: Bool = false,
        session: Session? = session(tabURL: nil), isUITesting: Bool = false
    ) -> LinkOpening {
        LinkOpening.decide(url: url, stored: stored, commandDown: commandDown, session: session, isUITesting: isUITesting)
    }

    @Test func sessionBrowserOpensANewTabAndCommandFlipsToTheSystem() {
        #expect(decide() == .openNew(Self.page))
        #expect(decide(commandDown: true) == .external(Self.page))
    }

    @Test func systemBrowserOpensExternallyAndCommandFlipsToTheSession() {
        let stored = LinkOpenMode.systemBrowser.rawValue
        #expect(decide(stored: stored) == .external(Self.page))
        #expect(decide(stored: stored, commandDown: true) == .openNew(Self.page))
    }

    @Test func storedGarbageOrNothingIsTheSessionBrowser() {
        #expect(decide(stored: "tabs-please") == .openNew(Self.page))
        #expect(decide(stored: nil) == .openNew(Self.page))
    }

    @Test func underUITestsTheSystemBrowserNeverOpens() {
        #expect(decide(commandDown: true, isUITesting: true) == .nothing)
        #expect(decide(stored: LinkOpenMode.systemBrowser.rawValue, isUITesting: true) == .nothing)
        // The session's browser still opens.
        #expect(decide(isUITesting: true) == .openNew(Self.page))
    }

    @Test func nonWebLinksDoNothing() {
        #expect(decide(URL(string: "mailto:a@b.test")!) == .nothing)
        #expect(decide(URL(string: "file:///etc/hosts")!, commandDown: true) == .nothing)
    }

    @Test func withNoLiveSessionTheLinkGoesToTheSystemBrowser() {
        #expect(decide(session: nil) == .external(Self.page))
        #expect(decide(session: Self.session(status: .archived)) == .external(Self.page))
        #expect(decide(session: nil, isUITesting: true) == .nothing)
    }

    @Test func aTabOnThePageIsFocusedAndOneOnTheOriginRetargeted() {
        #expect(decide(session: Self.session()) == .focus(Self.tab, url: Self.page, navigate: false))
        let other = URL(string: "http://127.0.0.1:8080/other")!
        #expect(decide(other, session: Self.session()) == .focus(Self.tab, url: other, navigate: true))
        #expect(decide(URL(string: "http://127.0.0.1:9090/")!, session: Self.session()) == .openNew(URL(string: "http://127.0.0.1:9090/")!))
    }

    @Test func aTabTheLayoutDoesNotPlaceIsNotReused() {
        #expect(decide(session: Self.session(placed: false)) == .openNew(Self.page))
        #expect(!LinkOpening.holds(Self.tab, in: Self.session(placed: false)))
        #expect(LinkOpening.holds(Self.tab, in: Self.session()))
        #expect(!LinkOpening.holds(Self.tab, in: nil))
    }
}

/// `WorkspaceActions.openLink` against a fake daemon: what it sends and what the window selects.
@MainActor @Suite(.timeLimit(.minutes(1))) struct LinkOpeningActionTests {
    typealias T = LinkOpeningTests
    nonisolated static let opened = BrowserTabID(host: T.host, local: "new")

    /// Answers `browser.open` with `opened`, `layout.apply` with the session uncollapsed, `browser.navigate` by
    /// `refusesUpdate`; records those requests (not the store's own). `closesTabOnUpdate`: the tab's close arrives before the update's refusal,
    /// once the test calls `release()`.
    private final class BrowserLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let sink: AsyncStream<SequencedEvent>.Continuation
        private let released: AsyncStream<Void>
        private let releaseSink: AsyncStream<Void>.Continuation
        private let session: Session
        private let refusesUpdate: Bool
        private let closesTabOnUpdate: Bool
        private let sent = Mutex<[Request]>([])
        var requests: [Request] { sent.withLock { $0 } }

        init(session: Session, refusesUpdate: Bool = false, closesTabOnUpdate: Bool = false) {
            self.session = session
            self.refusesUpdate = refusesUpdate
            self.closesTabOnUpdate = closesTabOnUpdate
            (events, sink) = AsyncStream<SequencedEvent>.makeStream()
            (released, releaseSink) = AsyncStream<Void>.makeStream()
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: T.host,
                snapshot: Snapshot(projects: [], sessions: [session]), seq: 0
            )
        }

        func release() { releaseSink.yield() }

        func request(_ request: Request) async throws -> Response {
            switch request {
            case .browserOpen, .browserNavigate, .layoutApply: sent.withLock { $0.append(request) }
            default: break
            }
            switch request {
            case .browserOpen: return .browserTab(LinkOpeningActionTests.opened)
            case .layoutApply:
                var updated = session
                updated.layout?.sideCollapsed = false
                return .session(updated)
            case .browserNavigate:
                if closesTabOnUpdate {
                    var closed = session
                    closed.browserTabs = []
                    closed.layout = SessionLayout(main: [.settings])
                    sink.yield(SequencedEvent(seq: 1, event: .sessionUpserted(closed)))
                    for await _ in released { break }
                }
                if refusesUpdate { throw ProtocolError(code: .notFound, message: "No such browser tab.") }
                return .accepted
            default: return .accepted
            }
        }

        func close() async { sink.finish() }
    }

    private final class SingleLinkConnector: DaemonConnecting, Sendable {
        let link: any DaemonLink
        init(_ link: any DaemonLink) { self.link = link }
        func connect() async throws -> any DaemonLink { link }
    }

    private static func connectedStore(_ link: BrowserLink) async -> DaemonStore {
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        _ = await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } }
        return store
    }

    @MainActor private final class Opened {
        var urls: [URL] = []
    }

    private func open(
        _ url: URL, commandDown: Bool = false, store: DaemonStore, scene: SceneModel, opened: Opened,
        session: SessionID = T.session().id
    ) async {
        await WorkspaceActions(store: store, scene: scene).openLink(
            url, commandDown: commandDown, in: session, stored: nil, isUITesting: false,
            openExternally: { opened.urls.append($0) })
    }

    private static func isOpen(_ request: Request) -> Bool { if case .browserOpen = request { true } else { false } }

    @Test func commandClickOpensTheSystemBrowserAndSendsNothing() async {
        let link = BrowserLink(session: T.session())
        let store = await Self.connectedStore(link)
        let opened = Opened()
        await open(T.page, commandDown: true, store: store, scene: SceneModel(), opened: opened)
        #expect(opened.urls == [T.page])
        #expect(link.requests.isEmpty)
        await store.stop()
    }

    @Test func aNewPageOpensANewTabSelectedInTheWindow() async {
        let link = BrowserLink(session: T.session(tabURL: nil))
        let store = await Self.connectedStore(link)
        let scene = SceneModel(), opened = Opened()
        let other = URL(string: "http://127.0.0.1:9090/")!
        await open(other, store: store, scene: scene, opened: opened)
        #expect(link.requests == [.browserOpen(BrowserOpenParams(sessionID: T.session().id, url: other.absoluteString, region: nil))])
        #expect(opened.urls.isEmpty)
        #expect(scene.errorMessage == nil)
        await store.stop()
    }

    @Test func theTabOnThePageIsRevealedAndSelectedWithoutRetargeting() async {
        let link = BrowserLink(session: T.session())
        let store = await Self.connectedStore(link)
        let scene = SceneModel(), opened = Opened()
        await open(T.page, store: store, scene: scene, opened: opened)
        // The side region was collapsed: it is opened, nothing is navigated.
        #expect(link.requests == [.layoutApply(LayoutApplyParams(sessionID: T.session().id, op: .setCollapsed(.side, false)))])
        var shown = T.session()
        shown.layout?.sideCollapsed = false
        #expect(scene.state.selection(in: shown).side == .browser(T.tab))
        #expect(scene.state.focus(in: shown) == .browser(T.tab))
        await store.stop()
    }

    @Test func aTabOnTheOriginIsRetargetedThenSelected() async {
        let link = BrowserLink(session: T.session())
        let store = await Self.connectedStore(link)
        let scene = SceneModel(), opened = Opened()
        let other = URL(string: "http://127.0.0.1:8080/other")!
        await open(other, store: store, scene: scene, opened: opened)
        #expect(link.requests.first == .browserNavigate(BrowserNavigateParams(tabID: T.tab, url: other.absoluteString)))
        #expect(scene.state.focus(in: T.session()) == .browser(T.tab))
        await store.stop()
    }

    @Test func aRetargetedTabInACollapsedRegionIsRevealedAndSelected() async {
        let link = BrowserLink(session: T.session())
        let store = await Self.connectedStore(link)
        let scene = SceneModel(), opened = Opened()
        let other = URL(string: "http://127.0.0.1:8080/other")!
        await open(other, store: store, scene: scene, opened: opened)
        // Retargeted first, then the collapsed side region is opened.
        #expect(link.requests == [
            .browserNavigate(BrowserNavigateParams(tabID: T.tab, url: other.absoluteString)),
            .layoutApply(LayoutApplyParams(sessionID: T.session().id, op: .setCollapsed(.side, false))),
        ])
        var shown = T.session()
        shown.layout?.sideCollapsed = false
        #expect(scene.state.selection(in: shown).side == .browser(T.tab))
        #expect(scene.state.focus(in: shown) == .browser(T.tab))
        #expect(scene.errorMessage == nil)
        #expect(opened.urls.isEmpty)
        await store.stop()
    }

    @Test func aTabClosedBeforeItsRetargetGetsANewTab() async {
        let link = BrowserLink(session: T.session(), refusesUpdate: true, closesTabOnUpdate: true)
        let store = await Self.connectedStore(link)
        let scene = SceneModel(), opened = Opened()
        let other = URL(string: "http://127.0.0.1:8080/other")!
        let clicking = Task { await open(other, store: store, scene: scene, opened: opened) }
        #expect(await HostScopeFixtures.eventually { store.session(T.session().id)?.browserTabs?.isEmpty == true })
        link.release()
        await clicking.value
        #expect(link.requests.last == .browserOpen(BrowserOpenParams(sessionID: T.session().id, url: other.absoluteString, region: nil)))
        #expect(scene.errorMessage == nil)
        await store.stop()
    }

    @Test func aRefusedRetargetOfATabStillThereIsReported() async {
        let link = BrowserLink(session: T.session(), refusesUpdate: true)
        let store = await Self.connectedStore(link)
        let scene = SceneModel(), opened = Opened()
        await open(URL(string: "http://127.0.0.1:8080/other")!, store: store, scene: scene, opened: opened)
        #expect(scene.errorMessage != nil)
        #expect(!link.requests.contains(where: Self.isOpen))
        await store.stop()
    }

    @Test func aSessionTheStoreDoesNotKnowSendsTheLinkToTheSystemBrowser() async {
        let link = BrowserLink(session: T.session())
        let store = await Self.connectedStore(link)
        let opened = Opened()
        await open(T.page, store: store, scene: SceneModel(), opened: opened, session: SessionID(host: T.host, local: "gone"))
        #expect(opened.urls == [T.page])
        #expect(link.requests.isEmpty)
        await store.stop()
    }
}
