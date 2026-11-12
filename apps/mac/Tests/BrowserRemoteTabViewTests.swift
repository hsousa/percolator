import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import Synchronization
import Testing
@testable import Percolator_Dev

/// `BrowserRemoteTabView` hosted in a window (#317): the media lease is taken once the view has a size, given back (and
/// the decoder forgotten) when it leaves the window, and taken again when the same view (state kept, size unchanged:
/// no geometry change) comes back.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserRemoteTabViewTests {
    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test func theLeaseFollowsTheViewsSizeAndAppearance() async throws {
        let model = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts())
        let host = model.local
        let tab = BrowserSceneTests.tab
        let session = BrowserSceneTests.session(layout: SessionLayout(side: [.browser(tab)], sideCollapsed: false))
        let key = BrowserTabKey(session: session.id, tab: tab)
        let scene = SceneModel()
        let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let hosting = NSHostingView(rootView: BrowserRemoteTabView(tabID: tab, session: session, scene: scene, host: host).environment(model))
        hosting.frame = frame
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let away = NSView(frame: frame)
        defer { window.contentView = away }

        window.contentView = hosting
        window.orderFront(nil)
        #expect(try await eventually { host.browserMedia.existing(key) != nil }, "the lease is taken once the view has a size")
        let first = host.browserMedia.existing(key)
        let decoder = host.browserMediaDecoders.decoder(for: key)
        #expect(decoder != nil)
        #expect(host.browserMediaDecoders.takeBudget(key) == BrowserMediaDecoders.defaultMaxPixels, "the session took the view's budget")
        #expect(scene.holdsShownBrowserPage(in: session), "a shown media tab keeps its session through a reconnect")

        // Out of the window: released, decoder forgotten.
        window.contentView = away
        #expect(try await eventually { host.browserMedia.existing(key) == nil }, "the lease is given back on disappear")
        #expect(host.browserMediaDecoders.decoder(for: key) == nil)
        #expect(!scene.holdsShownBrowserPage(in: session))

        // The same view back at the same size: the appear re-attaches (a new session with a new decoder).
        window.contentView = hosting
        #expect(try await eventually { host.browserMedia.existing(key) != nil }, "re-appearing re-attaches")
        #expect(host.browserMedia.existing(key) !== first)
        #expect(host.browserMediaDecoders.decoder(for: key) !== decoder)
        #expect(scene.holdsShownBrowserPage(in: session))
    }

    /// #418: the tab's open inspector docks below the page as a second media view (its own `.inspector` lease and
    /// decoder); it never counts as a shown page.
    @Test func anOpenInspectorTakesItsOwnMediaLease() async throws {
        let model = AppModel(options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts())
        let host = model.local
        let tab = BrowserSceneTests.tab
        var session = BrowserSceneTests.session(layout: SessionLayout(side: [.browser(tab)], sideCollapsed: false))
        session.browserTabs = [BrowserTab(id: tab, url: "", inspector: BrowserInspector())]
        let page = BrowserTabKey(session: session.id, tab: tab)
        let inspector = BrowserTabKey(session: session.id, tab: tab, surface: .inspector)
        let scene = SceneModel()
        let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let hosting = NSHostingView(rootView: BrowserRemoteTabView(tabID: tab, session: session, scene: scene, host: host).environment(model))
        hosting.frame = frame
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let away = NSView(frame: frame)
        defer { window.contentView = away }

        window.contentView = hosting
        window.orderFront(nil)
        #expect(try await eventually { host.browserMedia.existing(page) != nil && host.browserMedia.existing(inspector) != nil })
        #expect(host.browserMediaDecoders.decoder(for: inspector) != nil)
        #expect(host.browserMediaDecoders.decoder(for: inspector) !== host.browserMediaDecoders.decoder(for: page))
        scene.mediaTabDisappeared(tab)
        #expect(!scene.holdsShownBrowserPage(in: session), "only the page view counts as shown")
        scene.mediaTabAppeared(tab)

        // The inspector closes (daemon state): its view and lease go, the page's stays.
        session.browserTabs = [BrowserTab(id: tab, url: "")]
        hosting.rootView = BrowserRemoteTabView(tabID: tab, session: session, scene: scene, host: host).environment(model)
        #expect(try await eventually { host.browserMedia.existing(inspector) == nil })
        #expect(host.browserMediaDecoders.decoder(for: inspector) == nil)
        #expect(host.browserMedia.existing(page) != nil)
    }

    @Test func theInspectorsInputViewIsToldApart() {
        let viewport = BrowserRemoteViewport()
        let actions = BrowserRemoteSurfaceView.Actions(send: { _ in }, copySelection: { _ in nil })
        let page = BrowserRemoteSurfaceView(viewport: viewport, actions: actions)
        #expect(page.accessibilityIdentifier() == "browser-remote-surface" && page.accessibilityLabel() == "Web page")
        let inspector = BrowserRemoteSurfaceView(viewport: viewport, actions: actions, surface: .inspector)
        #expect(inspector.accessibilityIdentifier() == "browser-remote-inspector-surface" && inspector.accessibilityLabel() == "Web Inspector")
    }

    @Test func mediaTabsAreCountedPerAppearance() {
        let scene = SceneModel()
        let tab = BrowserSceneTests.tab
        let session = BrowserSceneTests.session(layout: SessionLayout(side: [.browser(tab)], sideCollapsed: false))
        #expect(!scene.holdsShownBrowserPage(in: session))
        // Moved between regions: the new place appears before the old one goes.
        scene.mediaTabAppeared(tab)
        scene.mediaTabAppeared(tab)
        scene.mediaTabDisappeared(tab)
        #expect(scene.holdsShownBrowserPage(in: session))
        scene.mediaTabDisappeared(tab)
        #expect(!scene.holdsShownBrowserPage(in: session))
        scene.mediaTabDisappeared(tab)
        scene.mediaTabAppeared(tab)
        #expect(scene.holdsShownBrowserPage(in: session), "a stray disappear never goes negative")
    }
}

/// The Session menu's browser commands on a daemon-toolbar tab (host/media) go to the toolbar's actions
/// (`SceneActions`); Open in Default Browser never hands this Mac a remote host's localhost URL.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserDaemonTabCommandsTests {
    static let host = HostID(rawValue: "h")
    static let tab = BrowserTabID(host: host, local: "b")

    static func session(url: String) -> Session {
        Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main", workspace: .root,
            status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0),
            layout: SessionLayout(main: [.browser(tab)]), browserTabs: [BrowserTab(id: tab, url: url)]
        )
    }

    /// Records the browser requests; answers everything `.accepted`.
    private final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events = AsyncStream<SequencedEvent>.makeStream().stream
        private let sent = Mutex<[Request]>([])
        var requests: [Request] { sent.withLock { $0 } }

        init(session: Session) {
            let project = Project(id: session.projectID, name: "demo", path: "/tmp/demo", isGitRepository: true)
            welcome = Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "h"),
                              snapshot: Snapshot(projects: [project], sessions: [session]), seq: 0)
        }

        func request(_ request: Request) async throws -> Response {
            if case .browserReload = request { sent.withLock { $0.append(request) } }
            return .accepted
        }

        func close() async {}
    }

    private final class Connector: DaemonConnecting, Sendable {
        let link: Link
        init(_ link: Link) { self.link = link }
        func connect() async throws -> any DaemonLink { link }
    }

    private final class Opened {
        var urls: [URL] = []
    }

    @Test func theCommandsActOnTheDaemonTab() async throws {
        let session = Self.session(url: "https://example.com/docs")
        let link = Link(session: session)
        let store = DaemonStore(connector: Connector(link))
        store.start()
        #expect(await HostScopeFixtures.eventually { store.session(session.id) != nil })
        let scene = SceneModel()
        scene.selectedSessionID = session.id
        scene.setFocus(.browser(Self.tab), in: session)
        let pasteboard = NSPasteboard(name: .init("test-\(UUID())"))
        defer { pasteboard.releaseGlobally() }
        let opened = Opened()
        let actions = SceneActions(scene: scene, store: store, isRemote: true, openExternally: { opened.urls.append($0) }, pasteboard: pasteboard)
        #expect(actions.focusedBrowser == Self.tab)

        actions.openLocation()
        #expect(scene.browserAddressFocusRequests[Self.tab] == 1)
        actions.copyPageURL()
        #expect(pasteboard.string(forType: .string) == "https://example.com/docs")
        #expect(actions.canOpenPageExternally)
        actions.openPageInDefaultBrowser()
        #expect(opened.urls == [URL(string: "https://example.com/docs")])
        actions.reloadPage()
        #expect(await HostScopeFixtures.eventually { link.requests == [.browserReload(BrowserTabTarget(tabID: Self.tab))] })
        await store.stop()
    }

    @Test func aRemoteHostsLocalhostIsNeverOpenedHere() {
        let tab = BrowserTab(id: Self.tab, url: "http://localhost:3000/login")
        #expect(BrowserDaemonTabURL.external(tab, isRemote: true) == nil)
        #expect(BrowserDaemonTabURL.external(BrowserTab(id: Self.tab, url: "http://127.0.0.1:8080/"), isRemote: true) == nil)
        #expect(BrowserDaemonTabURL.external(tab, isRemote: false) == URL(string: "http://localhost:3000/login"))
        #expect(BrowserDaemonTabURL.external(BrowserTab(id: Self.tab, url: "https://example.com/"), isRemote: true) == URL(string: "https://example.com/"))
        #expect(BrowserDaemonTabURL.page(tab) == URL(string: "http://localhost:3000/login"), "Copy URL keeps it as the host has it")
        #expect(BrowserDaemonTabURL.page(BrowserTab(id: Self.tab, url: "")) == nil)
        #expect(BrowserDaemonTabURL.external(BrowserTab(id: Self.tab, url: "about:blank"), isRemote: false) == nil)
    }
}
