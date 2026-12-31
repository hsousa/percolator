import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Synchronization
import Testing
@testable import Percolator_Dev

/// #634: an upsert of the selected session re-runs only the bodies whose inputs it changed. A context-usage tick (the
/// most frequent upsert while an agent works) re-runs no workspace and no tab bar; the agent surface is rebuilt only
/// when what it shows changed.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct WorkspaceBodyRunTests {
    typealias F = HostScopeFixtures
    nonisolated static let host = HostID(rawValue: "h")
    static let agent = AgentID(host: host, local: "a")
    static let terminal = TerminalID(host: host, local: "t")

    static func session() -> Session {
        Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main", workspace: .root,
            status: .running, agents: [Agent(id: agent, conversationID: nil, previousConversationIDs: [])],
            terminals: [TerminalInfo(id: terminal, name: "build", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0),
            // The terminal's tab is never selected: no terminal lease, only its title in the tab bar.
            layout: SessionLayout(main: [.agent(agent), .terminal(terminal)], bottom: [.diff], bottomCollapsed: true)
        )
    }

    /// A daemon with the one session that pushes the upserts the test sends; every request is accepted.
    final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let sink: AsyncStream<SequencedEvent>.Continuation
        private let seq = Mutex<UInt64>(0)

        convenience init(session: Session) { self.init(sessions: [session]) }

        /// Sessions of one project (the first's).
        init(sessions: [Session]) {
            let project = Project(id: sessions[0].projectID, name: "demo", path: "/tmp/demo", isGitRepository: true)
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: WorkspaceBodyRunTests.host,
                snapshot: Snapshot(projects: [project], sessions: sessions), seq: 0
            )
            (events, sink) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func upsert(_ session: Session) {
            let next = seq.withLock { value in
                value += 1
                return value
            }
            sink.yield(SequencedEvent(seq: next, event: .sessionUpserted(session)))
        }

        func request(_ request: Request) async throws -> Response { .accepted }
        func close() async { sink.finish() }
    }

    struct Connector: DaemonConnecting {
        let link: Link
        func connect() async throws -> any DaemonLink { link }
    }

    @MainActor struct Hosted {
        let app: AppModel
        let link: Link
        let probe: BodyProbe
        let window: NSWindow
        let session: Session

        func close() async {
            window.orderOut(nil)
            window.contentView = nil
            await app.hosts.stopAll()
        }
    }

    /// The window's detail column (what the app shows for a selected session) once its bodies have settled.
    func hosted(_ session: Session = Self.session(), prepare: (AppModel) -> Void = { _ in }) async -> Hosted {
        let link = Link(session: session)
        let app = AppModel(options: F.options(), hosts: F.hosts(local: Connector(link: link)))
        app.hosts.startAll()
        #expect(await F.eventually { app.store.session(session.id) != nil })
        prepare(app)
        let scene = SceneModel()
        scene.selectedSessionID = session.id
        let probe = BodyProbe()
        let frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        let hosting = NSHostingView(
            rootView: DetailView(scene: scene, host: app.local).environment(app).environment(\.bodyProbe, probe)
        )
        hosting.frame = frame
        let window = TestWindow(size: frame.size)
        window.contentView = hosting
        window.show()
        #expect(await F.eventually { probe.count(.workspace) > 0 && probe.count(.tabBar(.main)) > 0 && probe.count(.agentSurface) > 0 })
        await settle(probe)
        let hosted = Hosted(app: app, link: link, probe: probe, window: window, session: session)
        var touched = session, tick = 0.0
        await warmUp(probe) {
            tick += 1
            touched.lastActivityAt = session.lastActivityAt.addingTimeInterval(tick)
            await push(touched, to: hosted)
        }
        return hosted
    }

    /// Repeats `step`, a change no body but the surface body's shows, until it re-runs none of them (#1716). SwiftUI
    /// builds what it compares a view type's values with in the background, on the process's first use of the type; until
    /// then it compares raw bytes, never calls `==` and re-runs bodies whose inputs are equal. A step that always re-runs
    /// one fails at the test's time limit.
    func warmUp(_ probe: BodyProbe, step: () async -> Void) async {
        let skipped = Self.watched.filter { $0 != .surfaceBody }
        var before: [Int]
        repeat {
            before = skipped.map(probe.count)
            await step()
        } while skipped.map(probe.count) != before && !Task.isCancelled
    }

    static let watched: [BodyProbe.Body] = [.workspace, .tabBar(.main), .tabBar(.bottom), .surfaceBody, .agentSurface]

    /// Waits until no watched body has run for a quiet window (the first appearance's follow-up updates done). A window
    /// in which one runs starts another; the test's time limit bounds bodies that never settle.
    func settle(_ probe: BodyProbe) async {
        var last = Self.watched.map(probe.count)
        while await !staysFalse(for: .milliseconds(300), { Self.watched.map(probe.count) != last }) {
            if Task.isCancelled { return }
            last = Self.watched.map(probe.count)
        }
    }

    /// Sends `session` and waits until the surface body (which follows the whole session) has seen it: the same
    /// update re-runs any other body the change reaches.
    func push(_ session: Session, to hosted: Hosted) async {
        let before = hosted.probe.count(.surfaceBody)
        hosted.link.upsert(session)
        #expect(await F.eventually { hosted.probe.count(.surfaceBody) > before }, "the upsert reached the window")
        await settle(hosted.probe)
    }

    @Test func aContextUsageUpsertReRunsNoWorkspaceOrTabBar() async {
        let hosted = await hosted()
        let probe = hosted.probe
        let workspace = probe.count(.workspace), main = probe.count(.tabBar(.main))
        var ticked = hosted.session
        ticked.agents[0].context = ContextUsage(usedTokens: 1200, windowTokens: 200_000)
        await push(ticked, to: hosted)
        #expect(probe.count(.workspace) == workspace)
        #expect(probe.count(.tabBar(.main)) == main)
        await hosted.close()
    }

    /// #1430: a loaded panel tab's menu (Customize…) names its panel only at the click.
    @Test func aContextUsageUpsertReRunsNoTabBarWithALoadedPanel() async {
        var session = Self.session()
        let tab = PanelTabID(host: Self.host, local: "pn")
        session.panelTabs = [PanelTab(id: tab, panel: "my-issues")]
        session.layout = SessionLayout(main: [.agent(Self.agent), .panel(tab)], bottom: [.diff], bottomCollapsed: true)
        let key = PanelTabKey(session: session.id, tab: tab)
        let hosted = await hosted(session) { _ = $0.local.panelTabs.acquire(key) }
        let probe = hosted.probe
        let main = probe.count(.tabBar(.main))
        var ticked = session
        ticked.agents[0].context = ContextUsage(usedTokens: 1200, windowTokens: 200_000)
        await push(ticked, to: hosted)
        #expect(probe.count(.tabBar(.main)) == main)
        hosted.app.local.panelTabs.release(key)
        await hosted.close()
    }

    @Test func aGitSummaryUpsertRebuildsNoAgentSurface() async {
        let hosted = await hosted()
        let probe = hosted.probe
        let workspace = probe.count(.workspace), main = probe.count(.tabBar(.main)), agent = probe.count(.agentSurface)
        var changed = hosted.session
        changed.git = GitSummary(branch: "main", additions: 3)
        changed.lastActivityAt = Date(timeIntervalSince1970: 60)
        await push(changed, to: hosted)
        #expect(probe.count(.agentSurface) == agent)
        #expect(probe.count(.workspace) == workspace)
        #expect(probe.count(.tabBar(.main)) == main)
        await hosted.close()
    }

    /// #1676: a step of a divider's drag sizes the regions and runs nothing else of the workspace again.
    @Test func aDividersDragReRunsNoWorkspaceOrTabBar() async throws {
        var session = Self.session()
        session.layout = SessionLayout(main: [.agent(Self.agent)], side: [.diff], bottomCollapsed: true, sideCollapsed: false)
        let app = AppModel(options: F.options(), hosts: F.hosts(local: Connector(link: Link(session: session))))
        app.hosts.startAll()
        #expect(await F.eventually { app.store.session(session.id) != nil })
        let stored = try #require(app.store.session(session.id))
        let probe = BodyProbe(), drag = RegionDrag(), window = TestWindow(size: NSSize(width: 1000, height: 700))
        let content = NSHostingView(rootView: SessionWorkspaceView(
            facts: WorkspaceFacts(session: stored, projects: app.store.projects, providers: []), scene: SceneModel(), host: app.local, testDrag: drag)
            .environment(app).environment(\.bodyProbe, probe))
        window.contentView = content
        window.show()
        #expect(await F.eventually { probe.count(.agentSurface) > 0 })
        await settle(probe)
        func scrollViews(_ view: NSView) -> [NSView] { (view is NSScrollView ? [view] : []) + view.subviews.flatMap(scrollViews) }
        func widths() -> [CGFloat] { scrollViews(content).map(\.frame.width) }
        let ran = Self.watched.map(probe.count), shown = widths()
        for step in 1 ... 10 {
            drag.side = 0.5 - Double(step) * 0.01
            content.layoutSubtreeIfNeeded()
        }
        #expect(await F.eventually { widths() != shown }, "the regions follow the drag")
        await settle(probe)
        #expect(Self.watched.map(probe.count) == ran)
        window.orderOut(nil)
        window.contentView = nil
        await app.hosts.stopAll()
    }

    /// The control: a change the tab bar shows (a terminal's name) does re-run it (its title: `WorkspaceFactsTests`).
    @Test func aTerminalRenameReRunsTheStripThatShowsIt() async {
        let hosted = await hosted()
        let probe = hosted.probe
        let main = probe.count(.tabBar(.main))
        var renamed = hosted.session
        renamed.terminals[0].name = "tests"
        hosted.link.upsert(renamed)
        #expect(await F.eventually { probe.count(.tabBar(.main)) > main })
        await hosted.close()
    }
}
