import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import Percolator_Dev

/// The docked Web Inspector (#417): command title and enablement (split rules: PercolatorUI `BrowserInspectorSplitTests`).
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserInspectorTests {
    static let tabID = BrowserSceneTests.tab
    static let connected = DaemonStore.Connection.connected(daemonVersion: "t")

    static func tab(inspector: BrowserInspector? = nil) -> BrowserTab {
        BrowserTab(id: tabID, url: "https://a.test/", contextID: 5, inspector: inspector)
    }

    // MARK: Command

    @Test func theTitleFollowsTheDaemonsInspector() {
        #expect(BrowserInspectorCommand.title(Self.tab()) == "Show Web Inspector")
        #expect(BrowserInspectorCommand.title(Self.tab(inspector: BrowserInspector(contextID: 9))) == "Hide Web Inspector")
        #expect(BrowserInspectorCommand.title(Self.tab(inspector: BrowserInspector())) == "Hide Web Inspector", "open, no context yet")
        #expect(!BrowserInspectorCommand.isOpen(nil))
    }

    /// This Mac's and remote hosts' tabs alike (#418: a remote inspector is video), only while connected.
    @Test func itIsEnabledOnlyForATabOnAConnectedHost() {
        #expect(BrowserInspectorCommand.isEnabled(Self.tab(), connection: Self.connected))
        #expect(BrowserInspectorCommand.isEnabled(Self.tab(inspector: BrowserInspector()), connection: Self.connected), "Hide too")
        #expect(!BrowserInspectorCommand.isEnabled(nil, connection: Self.connected))
        #expect(!BrowserInspectorCommand.isEnabled(Self.tab(), connection: .reconnecting(attempt: 1)))
        #expect(!BrowserInspectorCommand.isEnabled(Self.tab(), connection: .connecting))
        #expect(!BrowserInspectorCommand.isEnabled(Self.tab(), connection: .stopped))
    }
}

/// Session > Show/Hide Web Inspector (⌥⌘I) acts on the focused daemon tab through `SceneActions` (#417).
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserInspectorMenuTests {
    /// Records the inspector requests; answers everything `.accepted`.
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
            switch request {
            case .browserInspectorOpen, .browserInspectorClose: sent.withLock { $0.append(request) }
            default: break
            }
            return .accepted
        }

        func close() async {}
    }

    private final class Connector: DaemonConnecting, Sendable {
        let link: Link
        init(_ link: Link) { self.link = link }
        func connect() async throws -> any DaemonLink { link }
    }

    private static let tab = BrowserDaemonTabCommandsTests.tab

    private func connected(inspector: BrowserInspector?) async -> (DaemonStore, Link, SceneModel) {
        var session = BrowserDaemonTabCommandsTests.session(url: "https://example.com/")
        session.browserTabs = [BrowserTab(id: Self.tab, url: "https://example.com/", inspector: inspector)]
        let link = Link(session: session)
        let store = DaemonStore(connector: Connector(link))
        store.start()
        #expect(await HostScopeFixtures.eventually { store.session(session.id) != nil })
        let scene = SceneModel()
        scene.selectedSessionID = session.id
        scene.setFocus(.browser(Self.tab), in: session)
        return (store, link, scene)
    }

    @Test func itOpensTheFocusedTabsInspector() async {
        let (store, link, scene) = await connected(inspector: nil)
        let actions = SceneActions(scene: scene, store: store)
        #expect(actions.canToggleWebInspector)
        #expect(actions.webInspectorTitle == "Show Web Inspector")
        actions.toggleWebInspector()
        #expect(await HostScopeFixtures.eventually { link.requests == [.browserInspectorOpen(BrowserTabTarget(tabID: Self.tab))] })
        await store.stop()
    }

    @Test func itClosesAnOpenInspector() async {
        let (store, link, scene) = await connected(inspector: BrowserInspector(contextID: 9))
        let actions = SceneActions(scene: scene, store: store)
        #expect(actions.webInspectorTitle == "Hide Web Inspector")
        actions.toggleWebInspector()
        #expect(await HostScopeFixtures.eventually { link.requests == [.browserInspectorClose(BrowserTabTarget(tabID: Self.tab))] })
        await store.stop()
    }

    /// #418: a remote host's tab opens its inspector too (shown as video).
    @Test func aRemoteTabOpensItsInspector() async {
        let (store, link, scene) = await connected(inspector: nil)
        let remote = SceneActions(scene: scene, store: store, isRemote: true)
        #expect(remote.canToggleWebInspector)
        remote.toggleWebInspector()
        #expect(await HostScopeFixtures.eventually { link.requests == [.browserInspectorOpen(BrowserTabTarget(tabID: Self.tab))] })
        await store.stop()
    }

    /// Refused before any request is made (the guard is synchronous: nothing can arrive later).
    @Test func anUnfocusedTabIsDisabled() async {
        let (store, link, _) = await connected(inspector: nil)
        // No session shown (the main selection of a browser-only layout counts as focused).
        let unfocused = SceneActions(scene: SceneModel(), store: store)
        #expect(unfocused.focusedBrowser == nil)
        #expect(!unfocused.canToggleWebInspector)
        #expect(unfocused.webInspectorTitle == "Show Web Inspector")
        #expect(link.requests.isEmpty)
        await store.stop()
    }
}
