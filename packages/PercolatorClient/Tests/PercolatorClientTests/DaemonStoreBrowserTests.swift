import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreBrowserTests {
    private func connected(_ welcome: Welcome, _ handler: @escaping @Sendable (Request) -> Response) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: welcome, responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func openAndSetAppearanceSendTheirRequests() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let tab = BrowserTabID(host: Fixtures.host, local: "b")
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { request in
            switch request {
            case .browserOpen: .browserTab(tab)
            case .browserSetAppearance: .accepted
            default: .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
            }
        }
        #expect(try await store.openBrowser(session: session.id, url: "", region: nil) == tab)
        let update = BrowserSetAppearanceParams(tabID: tab, appearance: .dark)
        try await store.setBrowserAppearance(tab: update.tabID, appearance: update.appearance)
        try await store.setBrowserAppearance(tab: tab, appearance: nil)
        #expect(link.intents.filter { $0.method.hasPrefix("browser.") } == [.browserOpen(BrowserOpenParams(sessionID: session.id, url: "", region: nil)), .browserSetAppearance(update),
            .browserSetAppearance(BrowserSetAppearanceParams(tabID: tab, appearance: nil))])
        await store.stop()
    }

    /// Find in a page and the reload that ignores the cache; a wrong answer throws.
    @Test(.timeLimit(.minutes(1)))
    func findAndReloadSendTheirRequests() async throws {
        let (project, session, tab) = Self.sessionWithTab()
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { request in
            if case .browserFind = request { return .browserFound(BrowserFound(count: 2, active: 1)) }
            return .accepted
        }
        #expect(store.supportsBrowserFind)
        #expect(try await store.findInBrowser(tab, text: "a") == BrowserFound(count: 2, active: 1))
        _ = try await store.findInBrowser(tab, text: "a", back: true)
        try await store.browserReload(tab)
        try await store.browserReload(tab, ignoringCache: true)
        #expect(link.intents.filter { $0.method.hasPrefix("browser.") } == [
            .browserFind(BrowserFindParams(tabID: tab, text: "a")), .browserFind(BrowserFindParams(tabID: tab, text: "a", back: true)),
            .browserReload(BrowserTabTarget(tabID: tab)), .browserReload(BrowserTabTarget(tabID: tab, ignoringCache: true)),
        ])
        await store.stop()

        let (other, _) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { _ in .accepted }
        await #expect(throws: ClientError.self) { _ = try await other.findInBrowser(tab, text: "a") }
        await other.stop()
    }

    /// #1666: Keep Awake and the sleeping tab's picture; a wrong answer throws.
    @Test(.timeLimit(.minutes(1)))
    func keepAwakeAndTheSleepPictureSendTheirRequests() async throws {
        let (project, session, tab) = Self.sessionWithTab()
        let picture = Data([1, 2, 3])
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { request in
            if case .browserSleepPicture = request { return .browserSleepPicture(BrowserSleepPicture(data: picture)) }
            return .accepted
        }
        #expect(store.supportsBrowserSleep)
        try await store.setBrowserKeepAwake(tab: tab, keepAwake: true)
        #expect(try await store.browserSleepPicture(of: tab) == picture)
        #expect(link.intents.filter { $0.method.hasPrefix("browser.") } == [
            .browserSetKeepAwake(BrowserSetKeepAwakeParams(tabID: tab, keepAwake: true)),
            .browserSleepPicture(BrowserTabTarget(tabID: tab)),
        ])
        await store.stop()

        let (other, _) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { _ in .accepted }
        await #expect(throws: ClientError.self) { try await other.browserSleepPicture(of: tab) }
        await other.stop()
    }

    /// #1680: Take Over and Hand Back; an older daemon offers neither.
    @Test(.timeLimit(.minutes(1)))
    func takingATabAndHandingItBackSendTheirRequests() async throws {
        let (project, session, tab) = Self.sessionWithTab()
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { _ in .accepted }
        #expect(store.supportsBrowserHold)
        try await store.setBrowserHeld(tab, held: true)
        try await store.setBrowserHeld(tab, held: false)
        #expect(link.intents.filter { $0.method.hasPrefix("browser.") } == [
            .browserSetHeld(BrowserSetHeldParams(tabID: tab, held: true)), .browserSetHeld(BrowserSetHeldParams(tabID: tab, held: false)),
        ])
        await store.stop()
        #expect(!ProtocolFeature.isSupported(method: "browser.setHeld", byPeer: 260))
    }

    /// #931: the address bar's local path rides `browser.navigate` `path` with an empty url; a refusal is thrown.
    @Test(.timeLimit(.minutes(1)))
    func navigatingToAPathSendsItAndThrowsARefusal() async throws {
        let (project, session, tab) = Self.sessionWithTab()
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { request in
            guard case .browserNavigate(let params) = request, params.path == "/missing.html" else { return .accepted }
            return .failure(ProtocolError(code: .notFound, message: "No file at /missing.html"))
        }
        try await store.navigateBrowser(tab, toPath: "~/site/index.html")
        await #expect(throws: ProtocolError.self) { try await store.navigateBrowser(tab, toPath: "/missing.html") }
        #expect(link.intents.filter { $0.method.hasPrefix("browser.") } == [
            .browserNavigate(BrowserNavigateParams(tabID: tab, url: "", path: "~/site/index.html")),
            .browserNavigate(BrowserNavigateParams(tabID: tab, url: "", path: "/missing.html")),
        ])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusalIsThrown() async {
        let project = Fixtures.project()
        let (store, _) = await connected(Fixtures.welcome(projects: [project])) { _ in
            .failure(ProtocolError(code: .notFound, message: "No such session"))
        }
        await #expect(throws: ProtocolError.self) {
            try await store.openBrowser(session: SessionID(host: Fixtures.host, local: "x"), url: "", region: .side)
        }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func everyTabHelperSendsItsRequest() async throws {
        let (project, session, tab) = Self.sessionWithTab()
        let viewport = BrowserViewport(w: 800, h: 600, scale: 2)
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { request in
            if case .browserGeometry = request { return .browserViewport(viewport) }
            return .accepted
        }
        let target = BrowserTabTarget(tabID: tab)
        let geometry = BrowserGeometryParams(tabID: tab, w: 800, h: 600, scale: 2)
        let input = BrowserInputParams(tabID: tab, args: ["type": "mouse", "phase": "down", "x": "1", "y": "2"])
        let zoom = BrowserZoomParams(tabID: tab, level: 1)
        try await store.navigateBrowser(tab, to: "https://b.test/")
        try await store.browserBack(tab)
        try await store.browserForward(tab)
        try await store.browserReload(tab)
        #expect(try await store.setBrowserGeometry(geometry) == viewport)
        try await store.sendBrowserInput(input)
        try await store.zoomBrowser(zoom)
        try await store.takeBrowserControl(tab)
        #expect(link.intents.filter { $0.method.hasPrefix("browser.") } == [
            .browserNavigate(BrowserNavigateParams(tabID: tab, url: "https://b.test/")), .browserBack(target), .browserForward(target),
            .browserReload(target), .browserGeometry(geometry), .browserInput(input), .browserZoom(zoom), .browserControl(target),
        ])
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aWrongAnswerOrARefusalIsThrown() async {
        let project = Fixtures.project()
        let tab = BrowserTabID(host: Fixtures.host, local: "b")
        let (store, _) = await connected(Fixtures.welcome(projects: [project])) { request in
            if case .browserGeometry = request { return .accepted }
            return .failure(ProtocolError(code: .browserTaken, message: "taken"))
        }
        await #expect(throws: ClientError.unexpectedResponse) {
            _ = try await store.setBrowserGeometry(BrowserGeometryParams(tabID: tab, w: 1, h: 1))
        }
        await #expect(throws: ProtocolError.self) { try await store.browserBack(tab) }
        await store.stop()
    }

    // MARK: Session topic (#319: a remote daemon refuses `browser.*` without `sub session:<id>`)

    private static func sessionWithTab() -> (Project, Session, BrowserTabID) {
        let project = Fixtures.project()
        var session = Fixtures.session("main", in: project)
        let tab = BrowserTabID(host: Fixtures.host, local: "b")
        session.browserTabs = [BrowserTab(id: tab, url: "https://a.test/")]
        return (project, session, tab)
    }

    private func remote(_ link: ScriptedLink, joinsTopics: Bool = true) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper, joinsTopics: joinsTopics)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    /// Every helper, plus the #255 `openBrowser`/`setBrowserAppearance`, holds the topic around its request.
    @Test(.timeLimit(.minutes(1)))
    func aRemoteStoreHoldsTheSessionTopicAroundEveryRequest() async throws {
        let (project, session, tab) = Self.sessionWithTab()
        let viewport = BrowserViewport(w: 1, h: 1, scale: 1)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]), responder: { request in
            switch request {
            case .browserOpen: .browserTab(tab)
            case .browserGeometry: .browserViewport(viewport)
            default: .accepted
            }
        })
        let store = await remote(link)
        let target = BrowserTabTarget(tabID: tab)
        let geometry = BrowserGeometryParams(tabID: tab, w: 1, h: 1)
        let input = BrowserInputParams(tabID: tab, args: ["type": "key"])
        let zoom = BrowserZoomParams(tabID: tab, level: 0)
        let update = BrowserSetAppearanceParams(tabID: tab, appearance: .dark)
        _ = try await store.openBrowser(session: session.id, url: "", region: nil)
        try await store.setBrowserAppearance(tab: update.tabID, appearance: update.appearance)
        try await store.navigateBrowser(tab, to: "https://b.test/")
        try await store.browserBack(tab)
        try await store.browserForward(tab)
        try await store.browserReload(tab)
        _ = try await store.setBrowserGeometry(geometry)
        try await store.sendBrowserInput(input)
        try await store.zoomBrowser(zoom)
        try await store.takeBrowserControl(tab)
        let requests: [Request] = [
            .browserOpen(BrowserOpenParams(sessionID: session.id, url: "", region: nil)), .browserSetAppearance(update),
            .browserNavigate(BrowserNavigateParams(tabID: tab, url: "https://b.test/")), .browserBack(target), .browserForward(target),
            .browserReload(target), .browserGeometry(geometry), .browserInput(input), .browserZoom(zoom), .browserControl(target),
        ]
        #expect(link.intents == requests.flatMap { [.sub(.session(session.id)), $0, .unsub(.session(session.id))] })
        #expect(store.topicHolds.isEmpty)
        await store.stop()
    }

    /// A refused request (thrown `ProtocolError`) and a wrong answer still release the hold.
    @Test(.timeLimit(.minutes(1)))
    func theTopicIsReleasedWhenTheRequestThrows() async {
        let (project, session, tab) = Self.sessionWithTab()
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]), responder: { request in
            if case .browserReload = request { return .failure(ProtocolError(code: .browserTaken, message: "taken")) }
            return .accepted
        })
        let store = await remote(link)
        await #expect(throws: ProtocolError.self) { try await store.browserReload(tab) }
        await #expect(throws: ClientError.unexpectedResponse) {
            _ = try await store.setBrowserGeometry(BrowserGeometryParams(tabID: tab, w: 1, h: 1))
        }
        let topic = Request.sub(.session(session.id)), untopic = Request.unsub(.session(session.id))
        #expect(link.intents == [
            topic, .browserReload(BrowserTabTarget(tabID: tab)), untopic,
            topic, .browserGeometry(BrowserGeometryParams(tabID: tab, w: 1, h: 1)), untopic,
        ])
        #expect(store.topicHolds.isEmpty)
        await store.stop()
    }

    /// A transport failure (the link drops mid-request) releases the hold too.
    @Test(.timeLimit(.minutes(1)))
    func theTopicIsReleasedWhenTheConnectionDrops() async {
        let (project, session, tab) = Self.sessionWithTab()
        let hold = Hold()
        let link = ScriptedLink(
            welcome: Fixtures.welcome(projects: [project], sessions: [session]),
            beforeAnswering: { request in if case .browserReload = request { await hold.arrive() } },
            throwsAfterDrop: true
        )
        let store = await remote(link)
        let request = Task { try await store.browserReload(tab) }
        await withDeadline("reload held", {
            await hold.arrived()
            #expect(store.topicHolds[session.id] == 1)
            link.drop()
            hold.release()
            await #expect(throws: ClientError.connectionClosed) { try await request.value }
        }, unpark: { hold.unpark() })
        #expect(store.topicHolds[session.id] == nil)
        await store.stop()
    }

    /// A request whose task is cancelled mid-flight still releases the hold once it returns.
    @Test(.timeLimit(.minutes(1)))
    func aCancelledRequestReleasesTheTopic() async {
        let (project, session, tab) = Self.sessionWithTab()
        let hold = Hold()
        let link = ScriptedLink(
            welcome: Fixtures.welcome(projects: [project], sessions: [session]),
            beforeAnswering: { request in if case .browserReload = request { await hold.arrive() } }
        )
        let store = await remote(link)
        let request = Task { try await store.browserReload(tab) }
        await withDeadline("reload held", {
            await hold.arrived()
            request.cancel()
            hold.release()
            _ = await request.result
        }, unpark: { hold.unpark() })
        #expect(link.intents == [.sub(.session(session.id)), .browserReload(BrowserTabTarget(tabID: tab)), .unsub(.session(session.id))])
        #expect(store.topicHolds.isEmpty)
        await store.stop()
    }

    /// Two requests in flight on one session share one hold: one `sub`, one `unsub` after the last answer.
    @Test(.timeLimit(.minutes(1)))
    func concurrentRequestsShareTheTopic() async throws {
        let (project, session, tab) = Self.sessionWithTab()
        let hold = Hold()
        let link = ScriptedLink(
            welcome: Fixtures.welcome(projects: [project], sessions: [session]),
            beforeAnswering: { request in if case .browserReload = request { await hold.arrive() } }
        )
        let store = await remote(link)
        let first = Task { try await store.browserReload(tab) }
        try await withDeadline("reload held", {
            await hold.arrived()
            try await store.browserBack(tab)
            #expect(store.topicHolds[session.id] == 1)
            hold.release()
            try await first.value
        }, unpark: { hold.unpark() })
        let target = BrowserTabTarget(tabID: tab)
        #expect(link.intents == [.sub(.session(session.id)), .browserReload(target), .browserBack(target), .unsub(.session(session.id))])
        #expect(store.topicHolds.isEmpty)
        await store.stop()
    }

    /// A topic something else holds already (a session model) sends no `sub`/`unsub`, and stays held.
    @Test(.timeLimit(.minutes(1)))
    func aTopicHeldAlreadyIsNotResent() async throws {
        let (project, session, tab) = Self.sessionWithTab()
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]))
        let store = await remote(link)
        await store.followSession(session.id)
        try await store.browserReload(tab)
        #expect(link.intents == [.sub(.session(session.id)), .browserReload(BrowserTabTarget(tabID: tab))])
        #expect(store.topicHolds[session.id] == 1)
        await store.stop()
    }

    /// This Mac's store (`joinsTopics: false`) sends no topic requests, and keeps no hold after.
    @Test(.timeLimit(.minutes(1)))
    func aLocalStoreSendsNoTopic() async throws {
        let (project, session, tab) = Self.sessionWithTab()
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]))
        let store = await remote(link, joinsTopics: false)
        try await store.browserReload(tab)
        try await store.setBrowserAppearance(tab: tab, appearance: .dark)
        #expect(link.intents == [
            .browserReload(BrowserTabTarget(tabID: tab)), .browserSetAppearance(BrowserSetAppearanceParams(tabID: tab, appearance: .dark)),
        ])
        #expect(store.topicHolds.isEmpty)
        await store.stop()
    }

    /// A tab the mirror doesn't know (no session to hold): sent plain, the daemon answers.
    @Test(.timeLimit(.minutes(1)))
    func anUnknownTabIsSentWithoutATopic() async throws {
        let (project, session, _) = Self.sessionWithTab()
        let other = BrowserTabID(host: Fixtures.host, local: "unknown")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project], sessions: [session]))
        let store = await remote(link)
        let update = BrowserSetAppearanceParams(tabID: other, appearance: .dark)
        try await store.setBrowserAppearance(tab: update.tabID, appearance: update.appearance)
        try await store.browserReload(other)
        #expect(link.intents == [.browserSetAppearance(update), .browserReload(BrowserTabTarget(tabID: other))])
        #expect(store.topicHolds.isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func viewerAttachAndAnswersSendTheirRequests() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let tab = BrowserTabID(host: Fixtures.host, local: "b")
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { _ in .accepted }
        #expect(store.linkGeneration == 1)
        try await store.setBrowserViewer(tab, attached: true)
        let answer = BrowserNativeAnswerParams(tabID: tab, id: 3, answer: .paths([]))
        try await store.answerBrowserNative(answer)
        #expect(link.intents.filter { $0.method.hasPrefix("browser.") }
            == [.browserViewerAttach(BrowserViewerAttachParams(tabID: tab, attached: true)), .browserNativeAnswer(answer)])
        await store.stop()
    }

    /// #417: open/close are plain requests; an inspector viewer attaches with its surface.
    @Test(.timeLimit(.minutes(1)))
    func inspectorRequestsSendTheirSurface() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let tab = BrowserTabID(host: Fixtures.host, local: "b")
        let (store, link) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { _ in .accepted }
        try await store.openBrowserInspector(tab)
        try await store.setBrowserViewer(tab, attached: true, surface: .inspector)
        try await store.closeBrowserInspector(tab)
        #expect(link.intents.filter { $0.method.hasPrefix("browser.") } == [
            .browserInspectorOpen(BrowserTabTarget(tabID: tab)),
            .browserViewerAttach(BrowserViewerAttachParams(tabID: tab, attached: true, surface: .inspector)),
            .browserInspectorClose(BrowserTabTarget(tabID: tab)),
        ])
        await store.stop()
    }

    /// A refusal reaches the caller (the window's alert).
    @Test(.timeLimit(.minutes(1)))
    func aRefusedInspectorOpenThrows() async throws {
        let project = Fixtures.project()
        let session = Fixtures.session("main", in: project)
        let tab = BrowserTabID(host: Fixtures.host, local: "b")
        let refusal = ProtocolError(code: .browserUnavailable, message: "no host")
        let (store, _) = await connected(Fixtures.welcome(projects: [project], sessions: [session])) { _ in .failure(refusal) }
        await #expect(throws: ProtocolError.self) { try await store.openBrowserInspector(tab) }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func eachNewLinkBumpsTheGeneration() async throws {
        let connector = ScriptedConnector()
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome(projects: []), responder: { _ in .accepted }))
        connector.enqueue(ScriptedLink(welcome: Fixtures.welcome(projects: []), responder: { _ in .accepted }))
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.linkGeneration == 1 }
        await store.restart()
        await waitUntil { store.linkGeneration == 2 }
        await store.stop()
    }
}
