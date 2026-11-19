import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Synchronization
import Testing
@testable import Percolator_Dev

/// #634: an upsert of the selected session re-runs only the bodies whose inputs it changed. A context-usage tick (the
/// most frequent upsert while an agent works) re-runs no workspace and no tab strip; the agent surface is rebuilt only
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
            // The terminal's tab is never selected: no terminal lease, only its title in the strip.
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
    func hosted() async -> Hosted {
        let session = Self.session()
        let link = Link(session: session)
        let app = AppModel(options: F.options(), hosts: F.hosts(local: Connector(link: link)))
        app.hosts.startAll()
        #expect(await F.eventually { app.store.session(session.id) != nil })
        let scene = SceneModel()
        scene.selectedSessionID = session.id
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
        #expect(await F.eventually { probe.count(.workspace) > 0 && probe.count(.tabStrip(.main)) > 0 && probe.count(.agentSurface) > 0 })
        await settle(probe)
        return Hosted(app: app, link: link, probe: probe, window: window, session: session)
    }

    static let watched: [BodyProbe.Body] = [.workspace, .tabStrip(.main), .tabStrip(.bottom), .surfaceBody, .agentSurface]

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

    @Test func aContextUsageUpsertReRunsNoWorkspaceOrTabStrip() async {
        let hosted = await hosted()
        let probe = hosted.probe
        let workspace = probe.count(.workspace), main = probe.count(.tabStrip(.main))
        var ticked = hosted.session
        ticked.agents[0].context = ContextUsage(usedTokens: 1200, windowTokens: 200_000)
        await push(ticked, to: hosted)
        #expect(probe.count(.workspace) == workspace)
        #expect(probe.count(.tabStrip(.main)) == main)
        await hosted.close()
    }

    @Test func aGitSummaryUpsertRebuildsNoAgentSurface() async {
        let hosted = await hosted()
        let probe = hosted.probe
        let workspace = probe.count(.workspace), main = probe.count(.tabStrip(.main)), agent = probe.count(.agentSurface)
        var changed = hosted.session
        changed.git = GitSummary(branch: "main", additions: 3)
        changed.lastActivityAt = Date(timeIntervalSince1970: 60)
        await push(changed, to: hosted)
        #expect(probe.count(.agentSurface) == agent)
        #expect(probe.count(.workspace) == workspace)
        #expect(probe.count(.tabStrip(.main)) == main)
        await hosted.close()
    }

    /// The control: a change the strip shows (a terminal's name) does re-run it (its title: `WorkspaceFactsTests`).
    @Test func aTerminalRenameReRunsTheStripThatShowsIt() async {
        let hosted = await hosted()
        let probe = hosted.probe
        let main = probe.count(.tabStrip(.main))
        var renamed = hosted.session
        renamed.terminals[0].name = "tests"
        hosted.link.upsert(renamed)
        #expect(await F.eventually { probe.count(.tabStrip(.main)) > main })
        await hosted.close()
    }
}
