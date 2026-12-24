import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import Percolator_Dev

/// #819: a shown bottom region with no tabs keeps its tab bar at the panel's top at the tab bar's height; the empty
/// state fills the rest rather than leaving blank space above the tab bar (which read as an overly tall tab bar).
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct EmptyBottomRegionLayoutTests {
    typealias F = HostScopeFixtures
    typealias W = WorkspaceBodyRunTests
    static let panel = NSRect(x: 0, y: 0, width: 900, height: 240)

    static func session(bottom: [Surface]) -> Session {
        var session = W.session()
        session.layout = SessionLayout(main: [.agent(W.agent)], bottom: bottom, bottomCollapsed: false)
        return session
    }

    /// The tab bar's row once the panel, hosted alone at `panel`'s size, has laid out its tab bar.
    func stripBar(bottom: [Surface]) async -> CGRect? {
        let session = Self.session(bottom: bottom)
        let link = W.Link(session: session)
        let app = AppModel(options: F.options(), hosts: F.hosts(local: W.Connector(link: link)))
        app.hosts.startAll()
        #expect(await F.eventually { app.store.session(session.id) != nil })
        let project = Project(id: session.projectID, name: "demo", path: "/tmp/demo", isGitRepository: true)
        let facts = WorkspaceFacts(session: session, projects: [project], providers: [])
        let scene = SceneModel()
        scene.selectedSessionID = session.id
        let frames = TabDropFrames()
        let selected = scene.selection(in: session.id, layout: facts.layout).bottom
        let hosting = NSHostingView(
            rootView: BottomRegion(facts: facts, selected: selected, scene: scene, host: app.local, frames: frames)
                .frame(width: Self.panel.width, height: Self.panel.height)
                .coordinateSpace(.named(TabDropFrames.space))
                .environment(app)
        )
        hosting.frame = Self.panel
        let window = TestWindow(size: Self.panel.size)
        window.contentView = hosting
        window.show()
        #expect(await F.eventually { (frames.tabBars[.bottom]?.bar.height ?? 0) > 0 })
        let bar = frames.tabBars[.bottom]?.bar
        window.orderOut(nil)
        window.contentView = nil
        await app.hosts.stopAll()
        return bar
    }

    @Test func anEmptyPanelKeepsItsStripAtTheTopAtStripHeight() async {
        let bar = await stripBar(bottom: [])
        #expect(bar?.minY == 0)
        #expect(bar?.height == TabDropFrames.stripHeight)
    }

    /// The control: a panel showing a tab lays its tab bar out the same way.
    @Test func aPanelWithATabKeepsItsStripAtTheTop() async {
        let bar = await stripBar(bottom: [.diff])
        #expect(bar?.minY == 0)
        #expect(bar?.height == TabDropFrames.stripHeight)
    }
}
