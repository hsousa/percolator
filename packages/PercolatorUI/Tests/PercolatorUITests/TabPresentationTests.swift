import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TabPresentationTests {
    static let host = HostID(rawValue: "h")
    static let terminal = TerminalID(host: host, local: "t")
    static func session(terminalState: TerminalState = .running, program: [String]? = nil) -> Session {
        Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "n",
            workspace: .root, status: .idle,
            agents: [Agent(id: AgentID(host: host, local: "a"), conversationID: nil, previousConversationIDs: [])],
            terminals: [
                TerminalInfo(
                    id: terminal, name: "build", command: "make", cwd: "/", state: terminalState,
                    createdAt: Date(timeIntervalSince1970: 0), program: program
                )
            ],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    @Test func eachKnownSurfaceHasATitleAndSymbol() {
        let session = Self.session()
        #expect(TabPresentation(surface: .agent(session.agents[0].id), session: session).title == "Agent")
        #expect(TabPresentation(surface: .diff, session: session).title == "Diff")
        let terminal = TabPresentation(surface: .terminal(Self.terminal), session: session)
        #expect(terminal.title == "build")
        #expect(terminal.symbol == "apple.terminal")
        #expect(!terminal.isExited)
        let tasks = TabPresentation(surface: .tasks(session.agents[0].id), session: session)
        #expect(tasks.title == "Tasks")
        #expect(tasks.symbol == "list.bullet.rectangle")
        #expect(!tasks.isExited)
    }

    /// A workspace's Overview (#1635) is no unsupported tab; another unknown kind is.
    @Test func aWorkspacesOverviewHasItsName() {
        let overview = TabPresentation(surface: .overview, session: Self.session())
        #expect(overview.title == "Overview" && overview.symbol == "square.grid.2x2" && !overview.isExited)
        #expect(TabPresentation(surface: .unknown(kind: "later", id: nil), session: Self.session()).title == "later")
    }

    /// #1454, #1621: always the provider's mark, with the agent's own state beside it; a neighbour's never shows.
    @Test func anAgentsTabShowsItsMarkAndItsState() {
        var session = Self.session()
        let agent = session.agents[0].id
        session.agents.append(Agent(id: AgentID(host: Self.host, local: "b"), conversationID: nil, previousConversationIDs: [], turn: .running))
        session.status = .running
        let claude = ProviderInfo(id: .claude, displayName: "Claude", available: true)
        let tab = { TabPresentation(surface: .agent($0), session: session, providers: [claude]) }
        #expect(tab(agent).state == nil && tab(agent).stateText == nil)
        #expect(tab(agent).providerIcon == ProviderIcon.icon(for: claude))
        #expect(tab(session.agents[1].id).state == .working && tab(session.agents[1].id).stateText == "Working")
        #expect(tab(session.agents[1].id).providerIcon == ProviderIcon.icon(for: claude), "a state never hides the mark")
        session.agents[0].unread = true
        #expect(tab(agent).state == .unread)
        #expect(TabPresentation(surface: .agent(agent), session: session).providerIcon == nil, "not reported yet: the plain symbol")
        #expect(TabPresentation(surface: .diff, session: session).state == nil)
    }

    @Test func aTasksTabNamesItsAgentBesideOthers() {
        var session = Self.session()
        let agent = session.agents[0].id
        session.agents[0].title = "Fix login"
        #expect(TabPresentation(surface: .tasks(agent), session: session).title == "Tasks")
        session.agents.append(Agent(id: AgentID(host: Self.host, local: "b"), conversationID: nil, previousConversationIDs: []))
        #expect(TabPresentation(surface: .tasks(agent), session: session).title == "Tasks: Fix login")
    }

    /// ADR 0056: an agent alone is its provider's name, beside others its own; the person's name always wins.
    @Test func anAgentTabIsNamedAfterItsProviderOrItself() {
        let providers = [ProviderInfo(id: .claude, displayName: "Claude", available: true), ProviderInfo(id: .codex, displayName: "Codex", available: true)]
        var session = Self.session()
        let agent = session.agents[0].id, other = AgentID(host: Self.host, local: "b")
        session.agents[0].title = "Fix login"
        let title = { (id: AgentID, session: Session) in TabPresentation(surface: .agent(id), session: session, providers: providers).title }
        #expect(title(agent, session) == "Claude")
        session.agents.append(Agent(id: other, conversationID: nil, previousConversationIDs: [], provider: .codex))
        #expect(title(agent, session) == "Fix login")
        #expect(title(other, session) == "Codex", "nothing to name it from yet")
        session.agents.removeLast()
        session.agents[0].name = "Reviewer"
        #expect(title(agent, session) == "Reviewer")
    }

    @Test func anExitedTerminalIsFlagged() {
        let session = Self.session(terminalState: .exited)
        #expect(TabPresentation(surface: .terminal(Self.terminal), session: session).isExited)
    }

    private func terminal(_ state: TerminalState = .running, program: [String]?) -> TabPresentation {
        TabPresentation(surface: .terminal(Self.terminal), session: Self.session(terminalState: state, program: program))
    }

    @Test func aTerminalShowsAndNamesItsProgramUnderAnUnchangedTitle() {
        let tab = terminal(program: ["nvim"])
        #expect(tab.programIcon != nil)
        #expect(tab.programIcon == ProgramIcon.resolve(["nvim"]))
        #expect(tab.programTitle == "build, running nvim")
        #expect(tab.title == "build")
        #expect(tab.symbol == "apple.terminal")
    }

    @Test func aProgramWithoutAnIconIsStillNamed() {
        let tab = terminal(program: ["my-tool", "zsh"])
        #expect(tab.programIcon == nil)
        #expect(tab.programTitle == "build, running my-tool")
    }

    @Test func aPromptAnOlderDaemonAndAnExitedTerminalNameNoProgram() {
        for tab in [terminal(program: nil), terminal(program: []), terminal(.exited, program: ["nvim"])] {
            #expect(tab.programIcon == nil)
            #expect(tab.programTitle == nil)
        }
        #expect(TabPresentation(surface: .files, session: Self.session(program: ["nvim"])).programTitle == nil)
    }

    @Test func aTerminalTheSessionNoLongerHasStillGetsATitle() {
        let session = Self.session()
        let ghost = TerminalID(host: Self.host, local: "ghost")
        #expect(TabPresentation(surface: .terminal(ghost), session: session).title == "Terminal")
    }

    @Test func anUnknownKindShowsItsName() {
        let presentation = TabPresentation(surface: .unknown(kind: "simulator", id: nil), session: Self.session())
        #expect(presentation.title == "simulator")
        #expect(presentation.symbol == "questionmark.square.dashed")
    }

    /// #475: a file preview tab is named after its file; a tab the session no longer has still gets a title.
    @Test func aPreviewTabIsNamedAfterItsFile() {
        var session = Self.session()
        let id = PreviewTabID(host: Self.host, local: "p")
        session.previewTabs = [PreviewTab(id: id, path: "/tmp/out/cv.pdf")]
        let preview = TabPresentation(surface: .preview(id), session: session)
        #expect(preview.title == "cv.pdf")
        #expect(preview.symbol == "doc.text.image")
        session.previewTabs = [PreviewTab(id: id, path: "docs/spec.md")]
        #expect(TabPresentation(surface: .preview(id), session: session).title == "spec.md")
        #expect(TabPresentation(surface: .preview(id), session: session).symbol == "doc.richtext")
        #expect(TabPresentation(surface: .preview(PreviewTabID(host: Self.host, local: "gone")), session: session).title == "Preview")
    }

    /// #1416: a panel tab is named after its panel until its renderer reads the manifest (#1419).
    @Test func aPanelTabIsNamedAfterItsPanel() {
        var session = Self.session()
        let id = PanelTabID(host: Self.host, local: "pn")
        session.panelTabs = [PanelTab(id: id, panel: "pr-queue")]
        let panel = TabPresentation(surface: .panel(id), session: session)
        #expect(panel.title == "pr-queue")
        #expect(panel.symbol == "rectangle.stack")
        #expect(!panel.isExited)
        #expect(TabPresentation(surface: .panel(PanelTabID(host: Self.host, local: "gone")), session: session).title == "Panel")
        #expect(panel.badge == nil)
    }

    /// #1419: once a run read the manifest, its title and symbol, and the tree's badge.
    @Test func aPanelTabShowsItsManifestTitleSymbolAndBadge() {
        var session = Self.session()
        let id = PanelTabID(host: Self.host, local: "pn")
        session.panelTabs = [PanelTab(id: id, panel: "pr-queue", title: "Pull requests", symbol: "arrow.triangle.pull", badge: PanelBadge(text: "4"))]
        let panel = TabPresentation(surface: .panel(id), session: session)
        #expect(panel.title == "Pull requests")
        #expect(panel.symbol == "arrow.triangle.pull")
        #expect(panel.badge == PanelBadge(text: "4"))
    }

    @Test func filesTabIsNamedFiles() {
        let presentation = TabPresentation(surface: .files, session: Self.session())
        #expect(presentation.title == "Files")
        #expect(presentation.symbol == "folder")
    }

    @Test func aBrowserTabShowsThePageTitleElseHostAndPortElseNewTab() {
        let id = BrowserTabID(host: Self.host, local: "b")
        var session = Self.session()
        session.browserTabs = [BrowserTab(id: id, url: "http://localhost:5173/docs", title: "Docs")]
        let titled = TabPresentation(surface: .browser(id), session: session)
        #expect(titled.title == "Docs")
        #expect(titled.symbol == "globe")
        #expect(!titled.isExited)
        session.browserTabs = [BrowserTab(id: id, url: "http://localhost:5173/docs", title: "  ")]
        #expect(TabPresentation(surface: .browser(id), session: session).title == "localhost:5173")
        session.browserTabs = [BrowserTab(id: id, url: "")]
        #expect(TabPresentation(surface: .browser(id), session: session).title == "New Tab")
        // A local file page without a <title> (ADR 0022) is named by its file.
        session.browserTabs = [BrowserTab(id: id, url: "file:///tmp/mock%20dir/index%20page.html")]
        #expect(TabPresentation(surface: .browser(id), session: session).title == "index page.html")
        session.browserTabs = [BrowserTab(id: id, url: "file:///")]
        #expect(TabPresentation(surface: .browser(id), session: session).title == "New Tab")
        session.browserTabs = nil
        #expect(TabPresentation(surface: .browser(id), session: session).title == "New Tab")
    }

    @Test func aBrowserTabCarriesItsFaviconOtherSurfacesNone() {
        let id = BrowserTabID(host: Self.host, local: "b")
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1])
        var session = Self.session()
        session.browserTabs = [BrowserTab(id: id, url: "https://example.com/", favicon: png)]
        let shown = TabPresentation(surface: .browser(id), session: session)
        #expect(shown.favicon == png)
        #expect(shown.symbol == "globe", "the fallback when the image doesn't decode")
        session.browserTabs = [BrowserTab(id: id, url: "https://example.com/")]
        #expect(TabPresentation(surface: .browser(id), session: session).favicon == nil)
        #expect(TabPresentation(surface: .browser(BrowserTabID(host: Self.host, local: "gone")), session: session).favicon == nil)
        #expect(TabPresentation(surface: .files, session: session).favicon == nil)
    }
}
