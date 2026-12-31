import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// What ⇧⌘T brings back (#1535).
@Suite(.timeLimit(.minutes(1))) struct ClosedTabsTests {
    static let host = HostID(rawValue: "h")
    static let main = AgentID(host: host, local: "main")
    static let extra = AgentID(host: host, local: "extra")
    static let shell = TerminalID(host: host, local: "shell")
    static let preset = TerminalID(host: host, local: "preset")
    static let page = BrowserTabID(host: host, local: "page")
    static let file = PreviewTabID(host: host, local: "file")
    static let phone = SimulatorTabID(host: host, local: "phone")
    static let panel = PanelTabID(host: host, local: "panel")

    static func session(_ local: String = "s", url: String = "https://example.com/a", status: SessionStatus = .idle) -> Session {
        let date = Date(timeIntervalSince1970: 0)
        var server = TerminalInfo(id: preset, name: "server", command: "npm start", cwd: "/", createdAt: date)
        server.preset = "server"
        var session = Session(
            id: SessionID(host: host, local: local), projectID: ProjectID(host: host, local: "p"), name: "n", workspace: .root, status: status,
            agents: [main, extra].map { Agent(id: $0, conversationID: nil, previousConversationIDs: []) },
            terminals: [TerminalInfo(id: shell, name: "zsh", command: nil, cwd: "/", createdAt: date), server],
            createdAt: date, lastActivityAt: date)
        session.browserTabs = [BrowserTab(id: page, url: url)]
        session.previewTabs = [PreviewTab(id: file, path: "a.md")]
        session.simulatorTabs = [SimulatorTab(id: phone, udid: "U")]
        var board = PanelTab(id: panel, panel: "board", props: ["q": .string("x")])
        board.state = ["f": .string("all")]
        board.tables = ["t": PanelTableColumns(hidden: ["a": true])]
        session.panelTabs = [board]
        session.layout = SessionLayout(
            main: [.agent(main), .agent(extra), .diff], bottom: [.terminal(shell), .terminal(preset)],
            side: [.browser(page), .preview(file), .simulator(phone), .panel(panel), .files])
        return session
    }

    /// `session` without `surface`'s tab and record, as the daemon leaves it.
    static func closing(_ surface: Surface, in session: Session) -> Session {
        var result = session
        var layout = session.effectiveLayout
        for region in LayoutRegion.allCases { layout.setSurfaces(layout.surfaces(in: region).filter { $0 != surface }, in: region) }
        result.layout = layout
        result.browserTabs?.removeAll { .browser($0.id) == surface }
        result.previewTabs?.removeAll { .preview($0.id) == surface }
        result.simulatorTabs?.removeAll { .simulator($0.id) == surface }
        result.panelTabs?.removeAll { .panel($0.id) == surface }
        result.terminals.removeAll { .terminal($0.id) == surface }
        if case .agent(let id) = surface, let index = result.agents.firstIndex(where: { $0.id == id }) {
            result.closedAgents = [result.agents.remove(at: index)]
        }
        return result
    }

    @Test(arguments: [
        (Surface.agent(extra), ClosedTab(content: .surface(.agent(extra)), region: .main, index: 1)),
        (.diff, ClosedTab(content: .surface(.diff), region: .main, index: 2)),
        (.files, ClosedTab(content: .surface(.files), region: .side, index: 4)),
        (.terminal(shell), ClosedTab(content: .terminal(preset: nil), region: .bottom, index: 0)),
        (.terminal(preset), ClosedTab(content: .terminal(preset: "server"), region: .bottom, index: 1)),
        (.browser(page), ClosedTab(content: .browser(url: "https://example.com/a"), region: .side, index: 0)),
        (.preview(file), ClosedTab(content: .preview(path: "a.md"), region: .side, index: 1)),
        (.simulator(phone), ClosedTab(content: .simulator(udid: "U"), region: .side, index: 2)),
        (.panel(panel), ClosedTab(
            content: .panel(
                name: "board", props: ["q": .string("x")], state: ["f": .string("all")], tables: ["t": PanelTableColumns(hidden: ["a": true])]), region: .side, index: 3)),
    ])
    func aClosedTabKeepsWhatItNeedsAndWhereItWas(surface: Surface, expected: ClosedTab) {
        let session = Self.session()
        #expect(ClosedTab(closing: surface, in: session) == expected)
        #expect(!expected.canReopen(in: session) || expected.content == .terminal(preset: nil) || expected.content == .terminal(preset: "server"),
                "still open: nothing to bring back")
        #expect(expected.canReopen(in: Self.closing(surface, in: session)))
        #expect(expected.canReopen(in: session, closing: [surface]), "closed, its event on the way")
    }

    @Test func aTabThatIsNotOpenOrOfAnUnknownKindIsNotKept() {
        var session = Self.session()
        #expect(ClosedTab(closing: .settings, in: session) == nil)
        session.layout?.main.append(.unknown(kind: "hologram", id: "1"))
        #expect(ClosedTab(closing: .unknown(kind: "hologram", id: "1"), in: session) == nil)
        session.browserTabs = nil
        #expect(ClosedTab(closing: .browser(Self.page), in: session) == nil, "no record left to read")
    }

    /// `browser.open` takes http(s) and file pages only.
    @Test(arguments: [
        ("http://localhost:3000/", "http://localhost:3000/"), ("file:///tmp/a.html", "file:///tmp/a.html"),
        ("about:blank", ""), ("chrome-error://chromewebdata/", ""), ("", ""),
    ])
    func aPageTheDaemonRefusesReopensAsANewTab(url: String, kept: String) {
        #expect(ClosedTab(closing: .browser(Self.page), in: Self.session(url: url))?.content == .browser(url: kept))
    }

    @Test func aNewBrowserTabAndADevicelessSimulatorReopenBesideOthersLikeThem() {
        var session = Self.session(url: "")
        session.simulatorTabs = [SimulatorTab(id: Self.phone)]
        #expect(ClosedTab(content: .browser(url: ""), region: .side, index: 0).canReopen(in: session))
        #expect(ClosedTab(content: .simulator(udid: nil), region: .side, index: 0).canReopen(in: session))
    }

    @Test func theNewestComesBackFirstAndEachOnce() {
        let session = Self.closing(.files, in: Self.closing(.diff, in: Self.session()))
        var closed = ClosedTabs()
        #expect(!closed.canReopen(in: session))
        closed.add(ClosedTab(content: .surface(.diff), region: .main, index: 2), in: session.id)
        closed.add(ClosedTab(content: .surface(.files), region: .side, index: 4), in: session.id)
        #expect(closed.canReopen(in: session))
        #expect(closed.takeLast(in: session)?.content == .surface(.files))
        #expect(closed.takeLast(in: session)?.content == .surface(.diff))
        #expect(closed.takeLast(in: session) == nil)
        #expect(!closed.canReopen(in: session))
    }

    /// Opened again another way, or its agent gone: skipped for the one before.
    @Test func aTabThatCannotComeBackIsSkipped() {
        let session = Self.closing(.diff, in: Self.session())
        var closed = ClosedTabs()
        let gone = AgentID(host: Self.host, local: "gone")
        closed.add(ClosedTab(content: .surface(.files), region: .side, index: 0), in: session.id)
        #expect(!closed.canReopen(in: session), "Files is open")
        closed.add(ClosedTab(content: .surface(.diff), region: .main, index: 0), in: session.id)
        closed.add(ClosedTab(content: .surface(.agent(gone)), region: .main, index: 0), in: session.id)
        closed.add(ClosedTab(content: .surface(.tasks(gone)), region: .main, index: 0), in: session.id)
        #expect(closed.canReopen(in: session))
        #expect(closed.takeLast(in: session)?.content == .surface(.diff))
        #expect(closed.takeLast(in: session) == nil)
    }

    /// ⇧⌘T right after ⌘W, before the session's event: the tab just closed, not an older one.
    @Test func aTabWhoseCloseHasNotReachedTheSessionComesBackFirst() {
        let session = Self.session()
        var closed = ClosedTabs()
        closed.add(ClosedTab(content: .surface(.settings), region: .side, index: 0), in: session.id)
        closed.add(ClosedTab(content: .surface(.diff), region: .main, index: 2), in: session.id)
        #expect(closed.canReopen(in: session, closing: [.diff]))
        #expect(closed.takeLast(in: session, closing: [.diff])?.content == .surface(.diff))
        #expect(closed.takeLast(in: session)?.content == .surface(.settings))
    }

    /// ADR 0056: closing the tab closed the agent; one open again (another device reopened it) has nothing to bring back.
    @Test func anAgentComesBackOnlyWhileItIsClosed() {
        let tab = ClosedTab(content: .surface(.agent(Self.extra)), region: .main, index: 1)
        var session = Self.closing(.agent(Self.extra), in: Self.session())
        #expect(tab.canReopen(in: session))
        session.closedAgents = nil
        #expect(!tab.canReopen(in: session), "no longer held")
        session = Self.session()
        session.layout?.main = []
        #expect(!tab.canReopen(in: session), "open, whatever its tab")
        let tasks = ClosedTab(content: .surface(.tasks(Self.extra)), region: .side, index: 0)
        #expect(tasks.canReopen(in: session))
        #expect(!tasks.canReopen(in: Self.closing(.agent(Self.extra), in: session)), "its agent is closed")
    }

    @Test func surfacesLeavingTogetherCollapseTheRegionsTheyEmpty() {
        let agent = Surface.agent(Self.extra), tasks = Surface.tasks(Self.extra)
        let layout = SessionLayout(main: [.diff], bottom: [tasks], side: [agent, .files])
        #expect(TabClose.emptying(removing: [agent, tasks], from: layout) == TabClose.emptying(.bottom))
        let both = SessionLayout(main: [], bottom: [], side: [agent, tasks], sideCollapsed: false)
        #expect(TabClose.emptying(removing: [agent, tasks], from: both) == TabClose.emptying(.side))
        #expect(TabClose.emptying(removing: [agent], from: SessionLayout(main: [agent])).isEmpty, "main never collapses")
        let hidden = SessionLayout(main: [], bottom: [agent], bottomCollapsed: true)
        #expect(TabClose.emptying(removing: [agent], from: hidden).isEmpty)
    }

    @Test func sessionsKeepTheirOwnAndTheOldestGoPastTheLimit() {
        let one = Self.session("one"), two = Self.session("two")
        var closed = ClosedTabs()
        for index in 0 ... ClosedTabs.limit {
            closed.add(ClosedTab(content: .terminal(preset: "\(index)"), region: .bottom, index: 0), in: one.id)
        }
        #expect(!closed.canReopen(in: two))
        var presets: [String] = []
        while case .terminal(let preset?) = closed.takeLast(in: one)?.content { presets.append(preset) }
        #expect(presets == (1 ... ClosedTabs.limit).reversed().map(String.init))
    }

    @Test func goneAndArchivedSessionsAreForgotten() {
        let kept = Self.session("kept"), archived = Self.session("archived", status: .archived), gone = Self.session("gone")
        let tab = ClosedTab(content: .terminal(preset: nil), region: .bottom, index: 0)
        var closed = ClosedTabs()
        for session in [kept, archived, gone] { closed.add(tab, in: session.id) }
        #expect(!closed.canReopen(in: archived), "an archived session's layout can't change")
        closed.prune(keeping: [kept, archived])
        var only = ClosedTabs()
        only.add(tab, in: kept.id)
        #expect(closed == only)
    }

    @Test func theNeighbourIsTheNextTabElseThePreviousAndNeverAClosingOne() {
        let layout = SessionLayout(main: [.settings], side: [.diff, .files, .browser(Self.page)])
        #expect(TabClose.neighbour(of: .diff, in: layout) == .files)
        #expect(TabClose.neighbour(of: .files, in: layout) == .browser(Self.page))
        #expect(TabClose.neighbour(of: .browser(Self.page), in: layout) == .files)
        #expect(TabClose.neighbour(of: .browser(Self.page), in: layout, closing: [.files]) == .diff)
        #expect(TabClose.neighbour(of: .diff, in: layout, closing: [.files, .browser(Self.page)]) == nil)
        #expect(TabClose.neighbour(of: .settings, in: layout) == nil, "never another region's")
        #expect(TabClose.neighbour(of: .terminal(Self.shell), in: layout) == nil)
    }
}
