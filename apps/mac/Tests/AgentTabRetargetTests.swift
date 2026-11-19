import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import Percolator_Dev

/// ADR 0016, #794: a session switch between agent tabs keeps the one agent surface (its transcript table and composer
/// field are the same AppKit views) and moves the tab's lease to the agent shown: one held use per shown agent, the
/// previous one warm, none once the tab is gone.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct AgentTabRetargetTests {
    typealias F = HostScopeFixtures
    typealias Run = WorkspaceBodyRunTests
    static let agents = [AgentID(host: Run.host, local: "a"), AgentID(host: Run.host, local: "b"), AgentID(host: Run.host, local: "c")]

    static func session(_ index: Int) -> Session {
        Session(
            id: SessionID(host: Run.host, local: "s\(index)"), projectID: ProjectID(host: Run.host, local: "p"), name: "s\(index)",
            workspace: .root, status: .running, agents: [Agent(id: agents[index], conversationID: nil, previousConversationIDs: [])],
            terminals: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0),
            layout: SessionLayout(main: [.agent(agents[index])], bottom: [.diff], bottomCollapsed: true)
        )
    }

    @MainActor struct Hosted {
        let app: AppModel
        let scene: SceneModel
        let probe: BodyProbe
        let window: NSWindow
        var registry: AgentSessionRegistry { app.local.agentSessions }

        func close() async {
            window.orderOut(nil)
            window.contentView = nil
            await app.hosts.stopAll()
        }
    }

    func hosted() async -> Hosted {
        let sessions = (0 ..< Self.agents.count).map(Self.session)
        let link = Run.Link(sessions: sessions)
        let app = AppModel(options: F.options(), hosts: F.hosts(local: Run.Connector(link: link)))
        app.hosts.startAll()
        #expect(await F.eventually { sessions.allSatisfy { app.store.session($0.id) != nil } })
        let scene = SceneModel()
        scene.selectedSessionID = sessions[0].id
        let probe = BodyProbe()
        let frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        let hosting = NSHostingView(
            rootView: DetailView(scene: scene, host: app.local).environment(app).environment(\.bodyProbe, probe)
        )
        hosting.frame = frame
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFront(nil)
        let hosted = Hosted(app: app, scene: scene, probe: probe, window: window)
        #expect(await F.eventually { table(in: window) != nil && field(in: window) != nil })
        return hosted
    }

    func find<View: NSView>(_ type: View.Type, in view: NSView?) -> View? {
        guard let view else { return nil }
        if let match = view as? View { return match }
        for child in view.subviews { if let match = find(type, in: child) { return match } }
        return nil
    }

    func table(in window: NSWindow) -> NSTableView? { find(NSTableView.self, in: window.contentView) }
    func field(in window: NSWindow) -> NSTextView? { find(NSTextView.self, in: window.contentView) }

    /// Selects the session and waits until the surface has shown its agent and the deferred release has run.
    func show(_ index: Int, in hosted: Hosted) async {
        hosted.scene.selectedSessionID = Self.session(index).id
        #expect(await F.eventually { hosted.registry.isHeld(Self.agents[index]) })
        #expect(await F.eventually {
            Self.agents.indices.allSatisfy { $0 == index || !hosted.registry.isHeld(Self.agents[$0]) }
        }, "only the shown agent is held")
    }

    @Test func aSwitchKeepsTheSurfacesAppKitViews() async throws {
        let hosted = await hosted()
        let shownTable = try #require(table(in: hosted.window))
        let shownField = try #require(field(in: hosted.window))
        await show(1, in: hosted)
        await show(0, in: hosted)
        #expect(table(in: hosted.window) === shownTable, "the transcript table is retargeted, not replaced")
        #expect(field(in: hosted.window) === shownField, "the composer field is kept")
        await hosted.close()
    }

    @Test func eachShownAgentIsHeldOnceAndThePreviousOneWarm() async {
        let hosted = await hosted()
        #expect(hosted.registry.isHeld(Self.agents[0]))
        await show(1, in: hosted)
        await show(2, in: hosted)
        #expect(hosted.registry.existing(Self.agents[0]) != nil, "warm, not stopped")
        #expect(hosted.registry.existing(Self.agents[1]) != nil)
        await show(0, in: hosted)
        #expect(hosted.registry.isHeld(Self.agents[0]))
        await hosted.close()
    }

    @Test func noUseIsLeftOnceTheTabIsGone() async {
        let hosted = await hosted()
        await show(1, in: hosted)
        hosted.window.contentView = nil
        #expect(await F.eventually { Self.agents.allSatisfy { !hosted.registry.isHeld($0) } })
        await hosted.close()
    }

    /// The tab's per-session objects are made for the shown session in the pass that shows it (kept while it stays), and
    /// the focus restore is decided once per agent shown, from the focus the window remembers for it.
    @Test func theTabsObjectsFollowTheShownAgentAndSession() async throws {
        let hosted = await hosted()
        let (scene, host) = (hosted.scene, hosted.app.local)
        let sessions = try (0 ... 1).map { try #require(host.store.session(Self.session($0).id)) }
        let target = AgentTabTarget(schedule: { _ in })
        let first = target.resolve(agent: Self.agents[0], session: sessions[0], scene: scene, host: host)
        #expect(first.transcriptFiles.session == sessions[0].id)
        let again = target.resolve(agent: Self.agents[0], session: sessions[0], scene: scene, host: host)
        #expect(again.transcriptFiles === first.transcriptFiles && again.linkPreviewer === first.linkPreviewer)
        #expect(again.session === first.session)

        #expect(first.wantsFocus, "nothing else remembered: the main selection, the agent")
        // Another agent of the same session: its own previewer and files (hover, viewer), not the first agent's.
        let sibling = target.resolve(agent: Self.agents[2], session: sessions[0], scene: scene, host: host)
        #expect(sibling.linkPreviewer !== first.linkPreviewer && sibling.transcriptFiles !== first.transcriptFiles)
        #expect(sibling.transcriptFiles.session == sessions[0].id)

        // The second session's diff panel open and focused: its agent doesn't take focus when shown.
        var open = sessions[1]
        open.layout?.bottomCollapsed = false
        scene.setFocus(.diff, in: open)
        let other = target.resolve(agent: Self.agents[1], session: open, scene: scene, host: host)
        #expect(other.transcriptFiles.session == sessions[1].id)
        #expect(other.linkPreviewer !== first.linkPreviewer)
        #expect(other.session !== first.session)
        #expect(!other.wantsFocus)
        scene.setFocus(.agent(Self.agents[1]), in: open)
        #expect(!target.resolve(agent: Self.agents[1], session: open, scene: scene, host: host).wantsFocus, "decided once per showing")
        _ = target.resolve(agent: Self.agents[0], session: sessions[0], scene: scene, host: host)
        #expect(target.resolve(agent: Self.agents[1], session: open, scene: scene, host: host).wantsFocus, "decided again when shown again")
        target.lease.release()
        await hosted.close()
    }
}
