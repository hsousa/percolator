import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

/// ⌘W, ⇧⌘T and where ⌘T aims (#1535).
@MainActor @Suite(.timeLimit(.minutes(1))) struct CloseTabActionTests {
    nonisolated static let host = HostID(rawValue: "h")
    nonisolated static let main = AgentID(host: host, local: "main")
    nonisolated static let extra = AgentID(host: host, local: "extra")
    nonisolated static let shell = TerminalID(host: host, local: "shell")
    nonisolated static let newTerminal = TerminalID(host: host, local: "new")
    nonisolated static let newPanel = PanelTabID(host: host, local: "new")
    nonisolated static let newPage = BrowserTabID(host: host, local: "new")
    nonisolated static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/tmp/demo", isGitRepository: true)

    /// The agents in main, a terminal in the bottom, Diff, Files and Settings in the side.
    static func session(side: [Surface] = [.diff, .files, .settings]) -> Session {
        let date = Date(timeIntervalSince1970: 0)
        var session = Session(
            id: SessionID(host: host, local: "s"), projectID: project.id, name: "main", workspace: .root, status: .idle,
            agents: [main, extra].map { Agent(id: $0, conversationID: nil, previousConversationIDs: []) },
            terminals: [TerminalInfo(id: shell, name: "zsh", command: nil, cwd: "/", createdAt: date)],
            createdAt: date, lastActivityAt: date)
        session.layout = SessionLayout(
            main: [.agent(main), .agent(extra)], bottom: [.terminal(shell)], side: side, sideCollapsed: side.isEmpty)
        return session
    }

    /// Records what it is asked; sends no events by itself, so the store's copy stays the one it began with (a slow daemon).
    private final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let feed: AsyncStream<SequencedEvent>.Continuation
        private let session: Session
        private let failure: (any Error & Sendable)?
        private let failsLayoutOnly: Bool
        private let page: BrowserTabID
        private let sent = Mutex<[Request]>([])
        var requests: [Request] { sent.withLock { $0 } }
        var closedAgents: [AgentCloseParams] { requests.compactMap { if case .agentClose(let params) = $0 { params } else { nil } } }
        var layouts: [[LayoutOp]] { requests.compactMap { if case .layoutApply(let params) = $0 { params.ops } else { nil } } }

        init(_ session: Session, failure: (any Error & Sendable)? = nil, failsLayoutOnly: Bool = false, page: BrowserTabID = newPage,
             isWorkspace: Bool = false) {
            var project = CloseTabActionTests.project
            if isWorkspace { project.workspaceSessionID = session.id }
            self.failsLayoutOnly = failsLayoutOnly
            self.page = page
            self.session = session
            (events, feed) = AsyncStream<SequencedEvent>.makeStream()
            self.failure = failure
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: session.id.host,
                snapshot: Snapshot(projects: [project], sessions: [session]), seq: 0)
        }

        func request(_ request: Request) async throws -> Response {
            switch request {
            case .agentClose, .agentReopen, .layoutApply, .terminalClose, .terminalOpen, .browserOpen, .panelOpen, .panelSetState, .panelSetColumns: break
            default: return .accepted
            }
            sent.withLock { $0.append(request) }
            let isLayout = if case .layoutApply = request { true } else { false }
            if let failure, isLayout || !failsLayoutOnly { throw failure }
            switch request {
            case .agentClose, .agentReopen: return .session(session)
            case .terminalOpen:
                return .terminal(TerminalInfo(
                    id: CloseTabActionTests.newTerminal, name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0)))
            case .browserOpen: return .browserTab(page)
            case .panelOpen(let params):
                return .panelTab(PanelTab(id: CloseTabActionTests.newPanel, panel: params.panel, props: params.props))
            case .layoutApply(let params):
                var updated = session
                var layout = session.effectiveLayout
                for operation in params.ops {
                    if case .openTab(let surface, let region, _) = operation { layout.setSurfaces(layout.surfaces(in: region) + [surface], in: region) }
                    if case .moveTab(let surface, let region, _) = operation { layout.setSurfaces(layout.surfaces(in: region) + [surface], in: region) }
                }
                updated.layout = layout
                return .session(updated)
            default: return .accepted
            }
        }

        func send(_ session: Session, seq: UInt64) { feed.yield(SequencedEvent(seq: seq, event: .sessionUpserted(session))) }

        func close() async {}
    }

    private struct Connector: DaemonConnecting {
        let link: Link
        func connect() async throws -> any DaemonLink { link }
    }

    private final class Regions: RegionFocusing {
        var isBlocked = false
        var window: NSWindow?
        func followFocus() {}
    }

    private static func store(_ link: Link) async -> DaemonStore {
        let store = DaemonStore(connector: Connector(link: link))
        store.start()
        _ = await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } }
        return store
    }

    // MARK: Close

    /// A second ⌘W before the daemon's event closes the neighbour, never the same tab again nor another region's.
    @Test func closingTheShownTabHandsItsFocusToTheNeighbour() async {
        let session = Self.session(), link = Link(session), scene = SceneModel()
        let store = await Self.store(link)
        let actions = WorkspaceActions(store: store, scene: scene)
        scene.select(.files, in: session)
        await actions.close(.files, in: session)
        #expect(scene.focusedSurface(in: session) == .settings)
        #expect(link.layouts == [[.closeTab(.files)]])
        // A tab closed in the background leaves the focus alone.
        scene.select(.agent(Self.main), in: session)
        await actions.close(.diff, in: session)
        #expect(scene.focusedSurface(in: session) == .agent(Self.main))
        await store.stop()
    }

    /// Both of a region's last tabs on their way out: the second collapses it, though the store still shows the first.
    @Test func closingARegionsLastTwoTabsAtOnceCollapsesIt() async {
        let session = Self.session(side: [.diff, .files]), link = Link(session), scene = SceneModel()
        let store = await Self.store(link)
        scene.closingTabs = [session.id: [.diff]]
        await WorkspaceActions(store: store, scene: scene).close(.files, in: session)
        #expect(link.layouts == [[.closeTab(.files)] + TabClose.emptying(.side)])
        await WorkspaceActions(store: store, scene: scene).close(.diff, in: session)
        #expect(link.layouts.count == 1, "already closing")
        await store.stop()
    }

    /// The daemon's answer may come before the session's event: until then the tab is neither closed again nor shown.
    @Test func aClosedTabStaysClosingUntilTheSessionDropsIt() async {
        var session = Self.session(side: [.diff, .files])
        let link = Link(session), scene = SceneModel(), store = await Self.store(link)
        let actions = WorkspaceActions(store: store, scene: scene)
        scene.selectedSessionID = session.id
        scene.select(.files, in: session)
        await actions.close(.files, in: session)
        await actions.close(.files, in: session)
        #expect(scene.closingTabs == [session.id: [.files]])
        #expect(SceneActions(scene: scene, store: store).canReopenTab, "Files can come back though the store still lists it")
        await actions.close(.diff, in: session)
        #expect(link.layouts == [[.closeTab(.files)], [.closeTab(.diff)] + TabClose.emptying(.side)])
        session.layout?.side = []
        link.send(session, seq: 1)
        #expect(await HostScopeFixtures.eventually { scene.closingTabs.isEmpty })
        await store.stop()
    }

    @Test func aRefusedCloseShowsTheTabAgainAndKeepsNothingToReopen() async {
        let session = Self.session(), link = Link(session, failure: ProtocolError(code: .invalidRequest, message: "no")), scene = SceneModel()
        let store = await Self.store(link)
        scene.select(.files, in: session)
        await WorkspaceActions(store: store, scene: scene).close(.files, in: session)
        #expect(scene.focusedSurface(in: session) == .files)
        #expect(scene.errorMessage != nil && scene.closedTabs == ClosedTabs() && scene.closingTabs.isEmpty)
        await store.stop()
    }

    /// Its neighbour's work doesn't count (#1454). An idle one is closed itself, never its tab alone.
    @Test func onlyAWorkingAgentsTabAsks() async {
        for working in [Self.main, Self.extra] {
            var session = Self.session()
            session.status = .running
            session.agents[working == Self.main ? 0 : 1].turn = .running
            let link = Link(session), scene = SceneModel(), store = await Self.store(link)
            WorkspaceActions(store: store, scene: scene).requestClose(.agent(Self.extra), in: session)
            #expect((scene.closeConfirmation != nil) == (working == Self.extra))
            if working == Self.main { #expect(await HostScopeFixtures.eventually { link.closedAgents == [.init(agentID: Self.extra)] }) }
            #expect(link.closedAgents.isEmpty == (working == Self.extra) && link.layouts.isEmpty)
            await store.stop()
        }
    }

    /// The daemon knows better than this copy: it asks, the tab stays, and the answer stops the work.
    @Test func anAgentTheDaemonSaysWorksAsksThenCloses() async {
        let session = Self.session(), refusal = ProtocolError(code: .workRunning, message: "works")
        let link = Link(session, failure: refusal), scene = SceneModel(), store = await Self.store(link)
        let actions = WorkspaceActions(store: store, scene: scene)
        scene.select(.agent(Self.extra), in: session)
        await actions.close(.agent(Self.extra), in: session)
        #expect(scene.closeConfirmation?.surface == .agent(Self.extra) && scene.errorMessage == nil)
        #expect(scene.focusedSurface(in: session) == .agent(Self.extra) && scene.closedTabs == ClosedTabs() && scene.closingTabs.isEmpty)
        await actions.close(.agent(Self.extra), stoppingWork: true, in: session)
        #expect(link.closedAgents == [.init(agentID: Self.extra), .init(agentID: Self.extra, force: true)])
        await store.stop()
    }

    /// Its Tasks tab goes with it: the side that held only that collapses.
    @Test func closingAnAgentCollapsesTheRegionsItsTabsLeaveEmpty() async {
        let session = Self.session(side: [.tasks(Self.extra)]), link = Link(session), scene = SceneModel()
        let store = await Self.store(link)
        await WorkspaceActions(store: store, scene: scene).close(.agent(Self.extra), in: session)
        #expect(link.closedAgents.map(\.agentID) == [Self.extra])
        #expect(link.layouts == [TabClose.emptying(.side)])
        #expect(scene.closedTabs != ClosedTabs())
        await store.stop()
    }

    // MARK: ⌘W's target

    @Test func commandWClosesTheTabOnlyInItsOwnWindow() async {
        let session = Self.session(), link = Link(session), scene = SceneModel(), regions = Regions()
        let store = await Self.store(link)
        var beeps = 0
        var actions = SceneActions(scene: scene, store: store)
        actions.beep = { beeps += 1 }
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        let other = NSWindow()
        other.isReleasedWhenClosed = false
        regions.window = window
        #expect(!actions.closeTab(key: window), "no session: the window closes")
        scene.selectedSessionID = session.id
        #expect(!actions.closeTab(key: window), "no regions shown")
        scene.regionFocus = regions
        scene.select(.files, in: session)
        #expect(!actions.closeTab(key: other), "another window is key")
        #expect(beeps == 0)
        regions.isBlocked = true
        #expect(actions.closeTab(key: window))
        #expect(beeps == 1 && link.layouts.isEmpty, "a sheet is up")
        regions.isBlocked = false
        #expect(actions.closeTab(key: window))
        #expect(await HostScopeFixtures.eventually { link.layouts == [[.closeTab(.files)]] })
        #expect(await HostScopeFixtures.eventually { scene.closedTabs != ClosedTabs() })
        await store.stop()
    }

    /// No agent's tab is special: the only one closes, and with nothing left ⌘W beeps.
    @Test func commandWClosesTheLastAgentAndBeepsInAnEmptySession() async {
        var session = Self.session(side: [])
        session.agents.removeLast()
        session.terminals = []
        session.layout = SessionLayout(main: [.agent(Self.main)])
        let link = Link(session), scene = SceneModel(), regions = Regions(), store = await Self.store(link)
        var beeps = 0
        var actions = SceneActions(scene: scene, store: store)
        actions.beep = { beeps += 1 }
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        regions.window = window
        scene.regionFocus = regions
        scene.selectedSessionID = session.id
        #expect(actions.closeTab(key: window) && beeps == 0)
        #expect(await HostScopeFixtures.eventually { link.closedAgents.map(\.agentID) == [Self.main] })
        session.agents = []
        session.layout = SessionLayout()
        link.send(session, seq: 1)
        #expect(await HostScopeFixtures.eventually { store.session(session.id)?.agents.isEmpty == true })
        #expect(actions.closeTab(key: window) && beeps == 1)
        await store.stop()
    }

    // MARK: A project's workspace (#1635)

    /// Selecting the project shows its workspace: every command acts there, and Overview is the one tab ⌘W leaves.
    @Test func aSelectedProjectsCommandsActOnItsWorkspace() async throws {
        var stored = Self.session(side: [])
        stored.agents = []
        stored.terminals = []
        stored.layout = SessionLayout(main: [.diff])
        let link = Link(stored, isWorkspace: true), scene = SceneModel(), regions = Regions(), store = await Self.store(link)
        var beeps = 0
        var actions = SceneActions(scene: scene, store: store)
        actions.beep = { beeps += 1 }
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        regions.window = window
        scene.regionFocus = regions
        #expect(!actions.hasSession)
        scene.selectedProjectID = Self.project.id
        let session = try #require(scene.sessionOnScreen(in: store))
        #expect(session.id == stored.id && scene.shows(session) && scene.sessionIDOnScreen(in: store) == session.id)
        #expect(actions.hasSession && !actions.canRenameSession && !actions.canRunSetup)
        #expect(actions.focusedDestination == PaletteDestination(region: .main))
        #expect(scene.selection(in: session).main == .overview)
        #expect(actions.closeTab(key: window) && beeps == 1 && link.layouts.isEmpty, "Overview never closes")
        actions.cycleTab(1)
        #expect(scene.selection(in: session).main == .diff)
        #expect(actions.closeTab(key: window) && beeps == 1)
        #expect(await HostScopeFixtures.eventually { link.layouts == [[.closeTab(.diff)]] })
        scene.selectedProjectID = nil
        #expect(scene.sessionOnScreen(in: store) == nil && !scene.shows(session))
        await store.stop()
    }

    @Test func projectSettingsAreATabOfItsWorkspace() async throws {
        var stored = Self.session(side: [])
        stored.layout = SessionLayout(main: [.agent(Self.main)])
        let link = Link(stored, isWorkspace: true), scene = SceneModel(), store = await Self.store(link)
        let actions = WorkspaceActions(store: store, scene: scene)
        actions.showProjectSettings(Self.project.id)
        #expect(scene.selectedProjectID == Self.project.id && scene.projectPageTabs.isEmpty)
        #expect(await HostScopeFixtures.eventually { link.layouts == [[.openTab(.settings, in: .main, at: nil)]] })
        var updated = stored
        updated.layout = SessionLayout(main: [.agent(Self.main), .settings])
        link.send(updated, seq: 1)
        #expect(await HostScopeFixtures.eventually { scene.sessionOnScreen(in: store).map { scene.selection(in: $0).main } == .settings })
        actions.showProjectOverview(Self.project.id)
        let session = try #require(scene.sessionOnScreen(in: store))
        #expect(scene.selection(in: session).main == .overview)
        await store.stop()
    }

    /// An older daemon, or a workspace that couldn't be made: the page with its picker.
    @Test func withoutAWorkspaceTheProjectsPageShows() async {
        let scene = SceneModel(), store = await Self.store(Link(Self.session()))
        WorkspaceActions(store: store, scene: scene).showProjectSettings(Self.project.id)
        #expect(scene.selectedProjectID == Self.project.id && scene.projectPageTabs[Self.project.id] == .settings)
        #expect(scene.sessionOnScreen(in: store) == nil && !SceneActions(scene: scene, store: store).hasSession)
        await store.stop()
    }

    @Test func openAimsAtTheFocusedRegion() async {
        let session = Self.session(), scene = SceneModel()
        let store = await Self.store(Link(session))
        let actions = SceneActions(scene: scene, store: store)
        #expect(actions.focusedDestination == nil)
        scene.selectedSessionID = session.id
        for (surface, region) in [(Surface.diff, LayoutRegion.side), (.terminal(Self.shell), .bottom), (.agent(Self.main), .main)] {
            scene.select(surface, in: session)
            #expect(actions.focusedDestination == PaletteDestination(region: region))
        }
        await store.stop()
    }

    // MARK: Reopen

    private func reopen(_ content: ClosedTab.Content, region: LayoutRegion = .side, failure: (any Error & Sendable)? = nil) async -> (Link, SceneModel) {
        let session = Self.session(side: []), link = Link(session, failure: failure), scene = SceneModel()
        let store = await Self.store(link)
        scene.selectedSessionID = session.id
        let actions = SceneActions(scene: scene, store: store)
        #expect(!actions.commandContext.canReopenTab)
        scene.closedTabs.add(ClosedTab(content: content, region: region, index: 1), in: session.id)
        #expect(actions.commandContext.canReopenTab)
        await WorkspaceActions(store: store, scene: scene).reopenClosedTab(in: session)
        await store.stop()
        return (link, scene)
    }

    @Test func aSingletonOpensAtItsPlaceInItsRegionShownAgain() async {
        let (link, scene) = await reopen(.surface(.diff))
        #expect(link.layouts == [[.openTab(.diff, in: .side, at: 1), .setCollapsed(.side, false)]])
        #expect(scene.rememberedFocus(in: Self.session().id) == .diff)
        #expect(scene.closedTabs == ClosedTabs() && scene.errorMessage == nil)
    }

    @Test func aTerminalComesBackAsANewOneOfItsPreset() async {
        let (link, scene) = await reopen(.terminal(preset: "server"), region: .main)
        guard case .terminalOpen(let params)? = link.requests.first else { return #expect(Bool(false), "no terminal.open") }
        #expect(params.preset == "server")
        #expect(link.layouts == [[.moveTab(.terminal(Self.newTerminal), to: .main, at: 1)]])
        #expect(scene.rememberedFocus(in: Self.session().id) == .terminal(Self.newTerminal))
    }

    @Test func aPageAndAPanelComeBackWithWhatTheyShowed() async {
        let (page, _) = await reopen(.browser(url: "https://example.com/"))
        guard case .browserOpen(let opened)? = page.requests.first else { return #expect(Bool(false), "no browser.open") }
        #expect(opened.url == "https://example.com/" && opened.region == .side)
        #expect(page.layouts == [[.moveTab(.browser(Self.newPage), to: .side, at: 1), .setCollapsed(.side, false)]])

        let (panel, _) = await reopen(.panel(name: "board", props: ["q": .string("x")], state: ["f": .string("all")], tables: ["t": PanelTableColumns(widths: ["a": 90])]))
        guard case .panelOpen(let params)? = panel.requests.first, case .panelSetState(let state)? = panel.requests.dropFirst().first
        else { return #expect(Bool(false), "no panel.open and panel.setState") }
        #expect(params.panel == "board" && params.props == ["q": .string("x")])
        #expect(state.tabID == Self.newPanel && state.state == ["f": .string("all")])
        guard case .panelSetColumns(let columns)? = panel.requests.dropFirst(2).first else { return #expect(Bool(false), "no panel.setColumns") }
        #expect(columns.tabID == Self.newPanel && columns.table == "t" && columns.columns == PanelTableColumns(widths: ["a": 90]))
    }

    /// The same agent, never a new one: it reopens, then its tab moves back to its place.
    @Test func anAgentReopensWithItsTabInItsPlace() async {
        var session = Self.session(side: [])
        session.closedAgents = [session.agents.removeLast()]
        session.layout?.main = [.agent(Self.main)]
        let link = Link(session), scene = SceneModel(), store = await Self.store(link)
        scene.closedTabs.add(ClosedTab(content: .surface(.agent(Self.extra)), region: .main, index: 0), in: session.id)
        await WorkspaceActions(store: store, scene: scene).reopenClosedTab(in: session)
        guard case .agentReopen(let params)? = link.requests.first else { return #expect(Bool(false), "no agent.reopen") }
        #expect(params.agentID == Self.extra)
        #expect(link.layouts == [[.moveTab(.agent(Self.extra), to: .main, at: 0)]])
        #expect(scene.rememberedFocus(in: session.id) == .agent(Self.extra))
        await store.stop()
    }

    /// A refusal (a deleted preset or file) would refuse again; a lost connection may not.
    @Test func aRefusedTabIsForgottenAndOneLostToTheConnectionIsKept() async {
        let refused = await reopen(.surface(.diff), failure: ProtocolError(code: .notFound, message: "gone")).1
        #expect(refused.errorMessage != nil && refused.closedTabs == ClosedTabs())
        let lost = await reopen(.surface(.diff), failure: ClientError.connectionClosed).1
        #expect(lost.errorMessage != nil && lost.closedTabs != ClosedTabs())
    }

    /// The terminal runs already: another try would start its preset twice.
    @Test func aTerminalMadeBeforeTheConnectionWentIsNotMadeAgain() async {
        let session = Self.session(side: []), scene = SceneModel()
        let store = await Self.store(Link(session, failure: ClientError.connectionClosed, failsLayoutOnly: true))
        scene.closedTabs.add(ClosedTab(content: .terminal(preset: "server"), region: .bottom, index: 0), in: session.id)
        await WorkspaceActions(store: store, scene: scene).reopenClosedTab(in: session)
        #expect(scene.errorMessage != nil && scene.closedTabs == ClosedTabs())
        await store.stop()
    }

    /// `browser.open` answers a local page with the tab on another of its anchors: that one stays where it is.
    @Test func aTabTheDaemonFoundOpenIsShownNeverMoved() async {
        let page = BrowserTabID(host: Self.host, local: "open")
        var session = Self.session(side: [])
        session.browserTabs = [BrowserTab(id: page, url: "file:///tmp/a.html")]
        session.layout?.main.append(.browser(page))
        let link = Link(session, page: page), scene = SceneModel(), store = await Self.store(link)
        scene.closedTabs.add(ClosedTab(content: .browser(url: "file:///tmp/a.html#notes"), region: .side, index: 0), in: session.id)
        await WorkspaceActions(store: store, scene: scene).reopenClosedTab(in: session)
        #expect(link.layouts.isEmpty && scene.focusedSurface(in: session) == .browser(page))
        await store.stop()
    }

    @Test func closedTabsGoWithTheirSessionAndHost() {
        let session = Self.session(), scene = SceneModel()
        let tab = ClosedTab(content: .surface(.diff), region: .side, index: 0)
        scene.closedTabs.add(tab, in: session.id)
        scene.reconcile(with: [session])
        #expect(scene.closedTabs != ClosedTabs())
        scene.reconcile(with: [])
        #expect(scene.closedTabs == ClosedTabs())
        scene.closedTabs.add(tab, in: session.id)
        scene.selectHost(.remote("other"))
        #expect(scene.closedTabs == ClosedTabs())
    }
}
