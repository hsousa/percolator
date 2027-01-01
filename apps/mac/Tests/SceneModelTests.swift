import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct SceneModelTests {
    static let host = HostID(rawValue: "h")
    static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main",
        workspace: .root, status: .idle, agents: [],
        createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
    )

    @Test func aWindowKeepsOneTasksModelPerAgent() {
        let model = SceneModel()
        let first = AgentID(host: Self.host, local: "a1"), second = AgentID(host: Self.host, local: "a2")
        #expect(model.tasksModel(for: first) === model.tasksModel(for: first))
        #expect(model.tasksModel(for: first) !== model.tasksModel(for: second))
    }

    @Test func tasksModelsAreNotSharedBetweenWindows() {
        let agent = AgentID(host: Self.host, local: "a1")
        #expect(SceneModel().tasksModel(for: agent) !== SceneModel().tasksModel(for: agent))
    }

    /// A daemon link whose `session.archive` fails with `error` and records what it was asked.
    private final class ArchiveRefusingLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events = AsyncStream<SequencedEvent>.makeStream().stream
        private let archives = Mutex<[SessionArchiveParams]>([])
        var archived: [SessionArchiveParams] { archives.withLock { $0 } }
        let code: ProtocolError.Code

        init(host: HostID, code: ProtocolError.Code = .workspaceDirty) {
            self.code = code
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: host,
                snapshot: Snapshot(projects: [], sessions: []), seq: 0
            )
        }

        func request(_ request: Request) async throws -> Response {
            guard case .sessionArchive(let params) = request else { return .accepted }
            archives.withLock { $0.append(params) }
            throw ProtocolError(code: code, message: "refused")
        }

        func close() async {}
    }

    /// A daemon link answering `session.unarchive` with `result`.
    private final class UnarchiveLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events = AsyncStream<SequencedEvent>.makeStream().stream
        let result: Result<Session, ProtocolError>

        init(host: HostID, result: Result<Session, ProtocolError>, projects: [Project] = [], sidebar: SidebarLayout? = nil) {
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: host,
                snapshot: Snapshot(projects: projects, sessions: [], sidebar: sidebar), seq: 0
            )
            self.result = result
        }

        func request(_ request: Request) async throws -> Response {
            guard case .sessionUnarchive = request else { return .accepted }
            return .session(try result.get())
        }

        func close() async {}
    }

    private final class SingleLinkConnector: DaemonConnecting, Sendable {
        let link: any DaemonLink
        init(_ link: any DaemonLink) { self.link = link }
        func connect() async throws -> any DaemonLink { link }
    }

    @Test func aDirtyWorktreeRefusingTheArchiveAsksAgainAndNeverAsksForRemoval() async {
        let link = ArchiveRefusingLink(host: Self.host)
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        #expect(await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } })
        let model = SceneModel()
        await WorkspaceActions(store: store, scene: model).requestArchive(Self.session)
        #expect(model.dirtyArchive?.session.id == Self.session.id)
        #expect(link.archived.map(\.removeWorktree) == [false])
        #expect(model.dirtyArchive?.refusal.reason == .uncommittedChanges)
        #expect(model.archiveRefusalTitle == "The worktree has uncommitted changes")
        #expect(model.errorMessage == nil)
        #expect(link.archived.map(\.force) == [false])
        await store.stop()
    }

    /// #656: unmerged commits are not uncommitted changes; the title outlives the dismissal (`dirtyArchive` nil).
    @Test func anUnmergedBranchRefusingTheArchiveAsksAgainInItsOwnWords() async {
        let link = ArchiveRefusingLink(host: Self.host, code: .branchUnmerged)
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        #expect(await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } })
        let model = SceneModel()
        await WorkspaceActions(store: store, scene: model).requestArchive(Self.session)
        #expect(model.dirtyArchive?.refusal.reason == .unmergedBranch)
        #expect(model.archiveRefusalTitle == "The branch has commits that aren't merged")
        #expect(model.errorMessage == nil)
        model.dirtyArchive = nil
        #expect(model.archiveRefusalTitle == "The branch has commits that aren't merged")
        await store.stop()
    }

    @Test func anyOtherArchiveFailureShowsTheErrorAndAsksNothing() async {
        let link = ArchiveRefusingLink(host: Self.host, code: .gitFailed)
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        #expect(await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } })
        let model = SceneModel()
        await WorkspaceActions(store: store, scene: model).requestArchive(Self.session)
        #expect(model.dirtyArchive == nil)
        #expect(model.errorMessage == "Git failed. (refused)")
        await store.stop()
    }

    /// #836: Archive asks the daemon `ifIdle` first; only its `workRunning` (something still runs) asks the person.
    @Test func archiveAsksOnlyWhenTheDaemonSaysWorkRuns() async {
        let link = ArchiveRefusingLink(host: Self.host, code: .workRunning)
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        #expect(await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } })
        let model = SceneModel()
        await WorkspaceActions(store: store, scene: model).requestArchive(Self.session)
        #expect(link.archived.map(\.ifIdle) == [true])
        #expect(link.archived.map(\.force) == [false])
        #expect(model.confirmingArchive?.session == Self.session)
        #expect(model.errorMessage == nil)
        #expect(model.archiving.isEmpty)
        await store.stop()
    }

    /// #836: a held session guard (`sessionBusy`: a rename, a create finishing) is no running work: an error, no
    /// confirmation.
    @Test func aBusyGuardIsNotRunningWork() async {
        let link = ArchiveRefusingLink(host: Self.host, code: .sessionBusy)
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        #expect(await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } })
        let model = SceneModel()
        await WorkspaceActions(store: store, scene: model).requestArchive(Self.session)
        #expect(model.confirmingArchive == nil)
        #expect(model.errorMessage == "The session is busy. (refused)")
        await store.stop()
    }

    /// #836: the confirmation stops the work (`stopWork`), never forces (uncommitted changes stay refused).
    @Test func theConfirmedArchiveStopsWorkWithoutForcing() async {
        let link = ArchiveRefusingLink(host: Self.host, code: .workspaceDirty)
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        #expect(await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } })
        let model = SceneModel()
        await WorkspaceActions(store: store, scene: model).answer(.stopWork, session: Self.session, flow: ArchiveFlow(sessionID: Self.session.id))
        #expect(link.archived.map(\.stopWork) == [true])
        #expect(link.archived.map(\.force) == [false])
        #expect(model.dirtyArchive?.refusal.reason == .uncommittedChanges)
        await store.stop()
    }

    /// #836: one archive per session at a time; a second click while one is in flight sends nothing.
    @Test func aSecondArchiveWhileOneIsInFlightSendsNothing() async {
        let link = ArchiveRefusingLink(host: Self.host, code: .gitFailed)
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        #expect(await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } })
        let model = SceneModel()
        model.archiving.insert(Self.session.id)
        await WorkspaceActions(store: store, scene: model).requestArchive(Self.session)
        #expect(link.archived.isEmpty)
        await store.stop()
    }

    @Test func openingTasksFocusesAnOpenTabWithoutAskingTheDaemon() async {
        let agent = AgentID(host: Self.host, local: "a1")
        var session = Self.session
        session.agents = [Agent(id: agent, conversationID: nil, previousConversationIDs: [])]
        session.layout = SessionLayout(main: [.agent(agent), .tasks(agent)])
        let model = SceneModel()
        let actions = WorkspaceActions(store: DaemonStore(connector: HostScopeFixtures.NeverConnects()), scene: model)
        await actions.openTasks(agent: agent, selecting: "t1#r", in: session)
        #expect(model.state.selection(in: session).main == .tasks(agent))
        #expect(model.tasksModel(for: agent).selectedKey == "t1#r")
        #expect(model.errorMessage == nil)
    }

    @Test func openingTasksAgainWithoutAKeyKeepsTheSelectedTask() async {
        let agent = AgentID(host: Self.host, local: "a1")
        var session = Self.session
        session.agents = [Agent(id: agent, conversationID: nil, previousConversationIDs: [])]
        session.layout = SessionLayout(main: [.agent(agent), .tasks(agent)])
        let model = SceneModel()
        let actions = WorkspaceActions(store: DaemonStore(connector: HostScopeFixtures.NeverConnects()), scene: model)
        await actions.openTasks(agent: agent, selecting: "t1#r", in: session)
        await actions.openTasks(agent: agent, in: session)
        #expect(model.tasksModel(for: agent).selectedKey == "t1#r")
    }

    @Test func openingTasksThatAreNotOpenAsksTheDaemonToOpenTheTab() async {
        let agent = AgentID(host: Self.host, local: "a1")
        var session = Self.session
        session.agents = [Agent(id: agent, conversationID: nil, previousConversationIDs: [])]
        let model = SceneModel()
        // The store never connects, so the layout request fails: the error shows that it was sent (`TabOpening` pins
        // that it is an `openTab(.tasks, in: .side)`; the store cannot record requests).
        #expect(TabOpening.ops(for: .tasks(agent), in: session.effectiveLayout) == [.openTab(.tasks(agent), in: .side, at: nil), .setCollapsed(.side, false)])
        let actions = WorkspaceActions(store: DaemonStore(connector: HostScopeFixtures.NeverConnects()), scene: model)
        await actions.openTasks(agent: agent, selecting: "t1#r", in: session)
        #expect(model.errorMessage != nil)
        // The refused request opened nothing, so nothing is selected.
        #expect(model.tasksModel(for: agent).selectedKey == nil)
        #expect(model.state.selection(in: session).main != .tasks(agent))
    }

    @Test func aCollapsedRegionHoldingTheTabIsRevealedBeforeAnythingIsSelected() async {
        let agent = AgentID(host: Self.host, local: "a1")
        var session = Self.session
        session.agents = [Agent(id: agent, conversationID: nil, previousConversationIDs: [])]
        session.layout = SessionLayout(main: [.agent(agent)], bottom: [.tasks(agent)], bottomCollapsed: true)
        let model = SceneModel()
        let actions = WorkspaceActions(store: DaemonStore(connector: HostScopeFixtures.NeverConnects()), scene: model)
        await actions.openTasks(agent: agent, selecting: "t1#r", in: session)
        // The reveal was asked for (and refused here): no selection happens before the daemon accepted it.
        #expect(model.errorMessage != nil)
        #expect(model.tasksModel(for: agent).selectedKey == nil)
    }

    @Test func aTasksTabOfAnotherAgentDoesNotCountAsOpen() async {
        let first = AgentID(host: Self.host, local: "a1"), second = AgentID(host: Self.host, local: "a2")
        var session = Self.session
        session.agents = [first, second].map { Agent(id: $0, conversationID: nil, previousConversationIDs: []) }
        session.layout = SessionLayout(main: [.agent(first), .agent(second), .tasks(first)])
        let model = SceneModel()
        let actions = WorkspaceActions(store: DaemonStore(connector: HostScopeFixtures.NeverConnects()), scene: model)
        await actions.openTasks(agent: second, in: session)
        #expect(model.errorMessage != nil)
    }

    @Test func restoringSelectsTheRestoredSession() async {
        var archived = Self.session
        archived.status = .archived
        var restored = archived
        restored.status = .idle
        let link = UnarchiveLink(host: Self.host, result: .success(restored))
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        #expect(await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } })
        let model = SceneModel()
        let failure = await WorkspaceActions(store: store, scene: model).restore(archived.id)
        #expect(failure == nil)
        #expect(model.selectedSessionID == restored.id)
        #expect(model.errorMessage == nil)
        await store.stop()
    }

    /// A group holding `session`'s project (#304).
    static let group = GroupID(host: host, local: "g")
    static let groupedLayout = SidebarLayout(entries: [.group(SidebarGroup(id: group, name: "Work", projectIDs: [session.projectID]))])

    /// The restored session's collapsed group expands, as for a selected one.
    @Test func restoringExpandsTheRestoredSessionsCollapsedGroup() async {
        let project = Project(id: Self.session.projectID, name: "demo", path: "/tmp/demo", isGitRepository: true)
        var restored = Self.session
        restored.status = .idle
        let link = UnarchiveLink(host: Self.host, result: .success(restored), projects: [project], sidebar: Self.groupedLayout)
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        #expect(await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } })
        let model = SceneModel()
        model.state.setGroup(Self.group, collapsed: true)
        let failure = await WorkspaceActions(store: store, scene: model).restore(restored.id)
        #expect(failure == nil)
        #expect(model.selectedSessionID == restored.id)
        #expect(!model.state.isCollapsed(group: Self.group))
        await store.stop()
    }

    @Test func aRefusedRestoreIsReportedInlineAndSelectsNothing() async {
        let link = UnarchiveLink(host: Self.host, result: .failure(ProtocolError(code: .worktreeMissing, message: "gone")))
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        #expect(await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } })
        let model = SceneModel()
        let failure = await WorkspaceActions(store: store, scene: model).restore(Self.session.id)
        #expect(failure == ErrorMessage.text(for: ProtocolError(code: .worktreeMissing, message: "gone")))
        // Inline on Home, never the window's alert.
        #expect(model.errorMessage == nil)
        #expect(model.selectedSessionID == nil)
        await store.stop()
    }

    @Test func anArchiveConfirmationIsWindowModal() {
        let model = SceneModel()
        #expect(!model.hasOtherPresentation)
        model.confirmingArchive = SceneModel.ArchiveAsk(session: Self.session)
        #expect(model.hasOtherPresentation)
        model.confirmingArchive = nil
        model.dirtyArchive = SceneModel.PendingArchive(session: Self.session, refusal: ArchiveRefusal(.uncommittedChanges, session: Self.session))
        #expect(model.hasOtherPresentation)
    }

    @Test func anAccountSwitchConfirmationIsWindowModal() {
        let model = SceneModel()
        model.confirmingAccountSwitch = SceneModel.AccountSwitch(sessionID: Self.session.id, agentID: AgentID(host: HostID(rawValue: "h"), local: "a"), accountID: nil, accountName: "System")
        #expect(model.hasOtherPresentation)
        model.confirmingAccountSwitch = nil
        #expect(!model.hasOtherPresentation)
    }

    /// A presented person approval (#492) keeps invitations, provider-loss alerts and the pairing prompt waiting, and goes
    /// with a host switch.
    @Test func aPresentedPersonApprovalIsWindowModalAndGoesWithTheHost() {
        let model = SceneModel()
        model.personApprovalID = "r1"
        #expect(model.hasOtherPresentation)
        #expect(!model.canPresentPairing(showingPairing: false))
        model.selectHost(.remote("h-studio"))
        #expect(model.personApprovalID == nil)
        #expect(!model.hasOtherPresentation)
    }

    /// A selection change wakes only the rows it selects and deselects (#633); every write path of `state` counts.
    @Test func isSelectedWakesOnlyTheTwoRowsASelectionChangeTouches() {
        let model = SceneModel()
        let a = SessionID(host: Self.host, local: "a"), b = SessionID(host: Self.host, local: "b")
        let c = SessionID(host: Self.host, local: "c")
        model.selectedSessionID = a
        let woken = Mutex(Set<String>())
        for id in [a, b, c] {
            withObservationTracking { _ = model.isSelected(id) } onChange: { woken.withLock { _ = $0.insert(id.local) } }
        }
        model.selectedSessionID = b
        #expect(woken.withLock { $0 } == ["a", "b"])
        #expect(!model.isSelected(a))
        #expect(model.isSelected(b))

        var restored = ClientSceneState()
        restored.selectedSession = c
        model.state = restored
        #expect(model.isSelected(c))
        #expect(!model.isSelected(b))
        model.selectedSessionID = nil
        #expect(!model.isSelected(c))
    }

    /// What the sidebar List body builds its model from (#633): a selection change doesn't wake it, a collapse or a host
    /// switch (another host's keys) does.
    @Test func collapsedGroupIDsFollowOnlyTheShownHostsCollapse() {
        let model = SceneModel()
        let group = GroupID(host: Self.host, local: "g")
        let wakes = Mutex(0)
        let track = { withObservationTracking { _ = model.collapsedGroupIDs } onChange: { wakes.withLock { $0 += 1 } } }
        track()
        model.selectedSessionID = Self.session.id
        #expect(wakes.withLock { $0 } == 0)
        model.state.setGroup(group, collapsed: true)
        #expect(wakes.withLock { $0 } == 1)
        #expect(model.collapsedGroupIDs == [group])
        track()
        model.state.selectedHost = .remote("other")
        #expect(wakes.withLock { $0 } == 2)
        #expect(model.collapsedGroupIDs.isEmpty)
    }

    @Test func quickSwitchChangesOnlyWhenTheItemsDo() {
        let model = SceneModel()
        let item = SidebarModel.QuickSwitchItem(id: Self.session.id, name: "main")
        model.setSessionOrder([item])
        #expect(model.quickSwitch == [item])
        let changes = Mutex(0)
        withObservationTracking { _ = model.quickSwitch } onChange: { changes.withLock { $0 += 1 } }
        model.setSessionOrder([item])
        #expect(changes.withLock { $0 } == 0)
        model.setSessionOrder([])
        #expect(changes.withLock { $0 } == 1)
    }

    @Test func switchingFollowsTheMenuItems() {
        let model = SceneModel()
        model.setSessionOrder([.init(id: Self.session.id, name: "main")])
        let actions = SceneActions(scene: model, store: DaemonStore(connector: HostScopeFixtures.NeverConnects()))
        actions.switchToSession(at: 3)
        #expect(model.selectedSessionID == nil)
        actions.switchToSession(at: 0)
        #expect(model.selectedSessionID == Self.session.id)
    }

    /// The registry's commands read the window through this (#864).
    @Test func theCommandContextReflectsTheWindow() {
        let model = SceneModel()
        model.setSessionOrder([.init(id: Self.session.id, name: "main")])
        let actions = SceneActions(scene: model, store: DaemonStore(connector: HostScopeFixtures.NeverConnects()))
        #expect(actions.commandContext == CommandContext(
            hasWindow: true, webInspectorTitle: actions.webInspectorTitle, quickSwitchNames: ["main"], canCycleSessions: true))
        model.selectedSessionID = Self.session.id
        #expect(actions.commandContext.hasSession)
        // Only the shown session is listed: nowhere to cycle to. The visit is in the history already.
        #expect(!actions.commandContext.canCycleSessions)
        #expect(!actions.commandContext.canGoBack)
        #expect(!actions.commandContext.browserFocused, "no browser tab has focus")
    }

    /// #866: a way into New Session is a one-shot request (taken once); a host switch or its project going drops it.
    @Test func aNewSessionRequestIsTakenOnceAndDroppedWithItsHostOrProject() {
        let model = SceneModel()
        let project = ProjectID(host: Self.host, local: "p")
        model.requestNewSession(in: project, prompt: "fix the build")
        #expect(model.takeNewSessionRequest() == NewSessionRequest(project: project, prompt: "fix the build"))
        #expect(model.takeNewSessionRequest() == nil)

        model.requestNewSession(in: project, prompt: "again")
        model.selectHost(.remote("other"))
        #expect(model.newSessionRequest == nil)

        model.requestNewSession(in: project, prompt: "gone")
        model.projectsChanged([], sessions: [])
        #expect(model.newSessionRequest == nil)
        // ⌘N names no project: kept whatever the projects.
        model.requestNewSession()
        model.projectsChanged([], sessions: [])
        #expect(model.newSessionRequest == NewSessionRequest(project: nil, prompt: ""))
    }

    /// A palette reopened while a create is in flight shows a blank draft, not the starting session's prompt.
    @Test func newSessionDraftIsBlankWhileACreateIsInFlight() async {
        let model = SceneModel()
        let source = SceneNewSessionSource()
        let app = Project(id: ProjectID(host: Self.host, local: "app"), name: "App", path: "/app", isGitRepository: false)
        source.projects = [app]
        var release: CheckedContinuation<Void, Never>?
        source.createGate = { await withCheckedContinuation { release = $0 } }
        let request = NewSessionRequest(project: nil, prompt: "")

        let first = model.newSessionDraft(on: .local, source: source, for: request, fallback: nil)
        let creating = Task { await first?.create(prompt: "start me") }
        #expect(await waitFor { release != nil })
        let reopened = model.newSessionDraft(on: .local, source: source, for: request, fallback: nil)
        #expect(reopened !== first && reopened?.prompt == "")
        #expect(model.newSessionDraft(on: .local, source: source, for: request, fallback: nil) === reopened)

        release?.resume()
        _ = await creating.value
    }

    /// One draft per window and host: ⌘N reopens it (a blank one on the shown project, a typed one on its own), a named
    /// project switches it, the banner's prompt replaces its text; a replaced store or a gone project starts a new one.
    @Test func newSessionDraftsAreKeptPerHost() {
        let model = SceneModel()
        let source = SceneNewSessionSource()
        let app = Project(id: ProjectID(host: Self.host, local: "app"), name: "App", path: "/app", isGitRepository: false)
        let site = Project(id: ProjectID(host: Self.host, local: "site"), name: "Site", path: "/site", isGitRepository: false)
        source.projects = [app, site]
        let request = { (project: ProjectID?, prompt: String) in NewSessionRequest(project: project, prompt: prompt) }

        let first = model.newSessionDraft(on: .local, source: source, for: request(nil, ""), fallback: site.id)
        #expect(first?.projectID == site.id, "no draft: the window's project")
        let moved = model.newSessionDraft(on: .local, source: source, for: request(nil, ""), fallback: app.id)
        #expect(moved === first && moved?.projectID == app.id, "blank: follows the window")
        let kept = model.newSessionDraft(on: .local, source: source, for: request(nil, ""), fallback: nil)
        #expect(kept?.projectID == app.id, "nothing shown: stays")
        _ = model.newSessionDraft(on: .local, source: source, for: request(nil, ""), fallback: site.id)
        first?.seed("half typed")
        let again = model.newSessionDraft(on: .local, source: source, for: request(nil, ""), fallback: app.id)
        #expect(again === first && again?.projectID == site.id && again?.prompt == "half typed")
        let named = model.newSessionDraft(on: .local, source: source, for: request(app.id, "from the banner"), fallback: nil)
        #expect(named === first && named?.projectID == app.id && named?.prompt == "from the banner")

        let other = model.newSessionDraft(on: Self.studio, source: SceneNewSessionSource(projects: [app]), for: request(nil, ""), fallback: nil)
        #expect(other !== first && other?.projectID == app.id, "another host: its own draft, its first project")

        let replaced = SceneNewSessionSource(projects: [app, site])
        #expect(model.newSessionDraft(on: .local, source: replaced, for: request(nil, ""), fallback: nil) !== first)

        model.projectsChanged([site], sessions: [])
        let fresh = model.newSessionDraft(on: .local, source: replaced, for: request(nil, ""), fallback: nil)
        #expect(fresh?.prompt == "" && fresh?.projectID == app.id, "its project went: the draft went with it")
        #expect(model.newSessionDraft(on: .local, source: SceneNewSessionSource(), for: request(nil, ""), fallback: nil) == nil)

        // A removed host's draft goes with it; the others stay.
        model.reconcile(withHosts: [.local])
        #expect(model.newSessionDrafts[Self.studio] == nil)
        #expect(model.newSessionDrafts[.local] != nil)
    }

    @Test func aRestoreNoticeStaysDismissedUntilTheTerminalIsRestoredAgain() {
        let id = TerminalID(host: Self.host, local: "t")
        var info = TerminalInfo(id: id, name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))
        let model = SceneModel()
        #expect(!model.showsRestoreNotice(for: info))
        info.restoredAt = Date(timeIntervalSince1970: 10)
        #expect(model.showsRestoreNotice(for: info))
        model.dismissRestoreNotice(for: info)
        #expect(!model.showsRestoreNotice(for: info))
        info.restoredAt = Date(timeIntervalSince1970: 20)
        #expect(model.showsRestoreNotice(for: info))
        info.restoredAt = nil
        model.dismissRestoreNotice(for: info)
        #expect(!model.showsRestoreNotice(for: info))
    }

    @Test func aDraftSurvivesRestoreAndIsDroppedWhenItsAgentIsGone() {
        let agent = AgentID(host: Self.host, local: "a")
        var session = Self.session
        session.agents = [Agent(id: agent, conversationID: nil, previousConversationIDs: [])]
        let model = SceneModel()
        model.setDraft("unsent", for: agent)
        let restored = SceneModel()
        restored.restore(from: model.state.encoded(), knownHosts: [.local]) { _ in [session] }
        #expect(restored.state.draft(for: agent) == "unsent")
        model.setDraft("", for: agent)
        #expect(model.state.drafts.isEmpty)
        let pruned = SceneModel()
        pruned.restore(from: restored.state.encoded(), knownHosts: [.local]) { _ in [Self.session] }
        #expect(pruned.state.draft(for: agent) == "")
    }

    /// The composer's attachments (#130) survive a restore (ready items only; an upload can't resume) and go with their agent.
    @Test func draftAttachmentsSurviveRestoreReadyOnly() {
        let agent = AgentID(host: Self.host, local: "a")
        var session = Self.session
        session.agents = [Agent(id: agent, conversationID: nil, previousConversationIDs: [])]
        let info = AttachmentInfo(id: AttachmentID(hashing: Data([1])), name: "a.png", kind: .image, mimeType: "image/png", size: 1)
        var draft = ComposerAttachments()
        let ready = UploadToken()
        _ = draft.add(name: "a.png", kind: .image, size: 1, token: ready)
        _ = draft.add(name: "b.pdf", kind: .file, size: 2, token: UploadToken())
        draft.apply([ready: .ready(info)])
        let model = SceneModel()
        model.setDraftAttachments(draft, for: agent)
        #expect(model.state.draftAttachments(for: agent) == draft) // in memory: as given, uploads included
        let restored = SceneModel()
        restored.restore(from: model.state.encoded(), knownHosts: [.local]) { _ in [session] }
        let back = restored.state.draftAttachments(for: agent)
        #expect(back.items.map(\.number) == [1])
        #expect(back.items.first?.info == info && back.items.first?.state == .ready && back.items.first?.token == nil)
        #expect(back.nextNumber == 3)
        model.setDraftAttachments(ComposerAttachments(), for: agent)
        #expect(model.state.draftAttachments.isEmpty)
        let pruned = SceneModel()
        pruned.restore(from: restored.state.encoded(), knownHosts: [.local]) { _ in [Self.session] }
        #expect(pruned.state.draftAttachments(for: agent).isEmpty)
    }

    @Test func restoresWhatItEncoded() {
        let model = SceneModel()
        model.state.selectedSession = Self.session.id
        model.state.setGroup(Self.group, collapsed: true)
        let restored = SceneModel()
        restored.restore(from: model.state.encoded(), knownHosts: [.local]) { _ in nil }
        #expect(restored.state == model.state)
    }

    @Test func aGarbledStoredStateLeavesTheModelAtItsDefaults() {
        let model = SceneModel()
        model.restore(from: "not json", knownHosts: [.local]) { _ in nil }
        #expect(model.state == ClientSceneState())
    }

    @Test func reconcilingDropsASelectionForASessionTheDaemonNoLongerHas() {
        let model = SceneModel()
        model.state.selectedSession = Self.session.id
        model.reconcile(with: [])
        #expect(model.state.selectedSession == nil)
    }

    @Test func restoringWithTheSessionsKnownDropsAStaleSelectionRegardlessOfOrder() {
        var stale = ClientSceneState()
        stale.selectedSession = Self.session.id
        let model = SceneModel()
        model.reconcile(with: [])  // connect won the race: nothing to reconcile yet
        model.restore(from: stale.encoded(), knownHosts: [.local]) { _ in [] }
        #expect(model.state.selectedSession == nil)

        let kept = SceneModel()
        kept.restore(from: stale.encoded(), knownHosts: [.local]) { _ in [Self.session] }
        #expect(kept.state.selectedSession == Self.session.id)

        let offline = SceneModel()
        offline.restore(from: stale.encoded(), knownHosts: [.local]) { _ in nil }
        #expect(offline.state.selectedSession == Self.session.id)
    }

    @Test func archivingTheSelectedSessionLandsOnItsProjectPageWithNoHistory() {
        let model = SceneModel()
        model.state.selectedSession = Self.session.id
        model.didArchive(SessionID(host: Self.host, local: "other"), project: Self.session.projectID) { _ in true }
        #expect(model.state.selectedSession == Self.session.id)
        model.didArchive(Self.session.id, project: Self.session.projectID) { _ in true }
        #expect(model.state.selection == .project(Self.session.projectID))
    }

    @Test func archivingTheSelectedSessionLandsOnThePreviousOne() {
        let model = SceneModel()
        let earlier = SessionID(host: Self.host, local: "earlier")
        model.selectedSessionID = earlier
        model.selectedSessionID = Self.session.id
        model.didArchive(Self.session.id, project: Self.session.projectID) { _ in true }
        #expect(model.selectedSessionID == earlier)
        #expect(!model.canGoForward)
    }

    @Test func backAndForwardFollowTheVisitedSelectionsAndTheirFlags() {
        let model = SceneModel()
        let earlier = SessionID(host: Self.host, local: "earlier")
        #expect(!model.canGoBack && !model.canGoForward)
        model.selectedSessionID = earlier
        model.selectedSessionID = Self.session.id
        #expect(model.canGoBack && !model.canGoForward)
        model.goBack { _ in true }
        #expect(model.selectedSessionID == earlier)
        #expect(!model.canGoBack && model.canGoForward)
        model.goForward { _ in true }
        #expect(model.selectedSessionID == Self.session.id)
    }

    @Test func cyclingSessionsFollowsTheSidebarOrder() {
        let model = SceneModel()
        let second = SessionID(host: Self.host, local: "second")
        #expect(!model.canCycleSessions)
        model.setSessionOrder([.init(id: Self.session.id, name: "main"), .init(id: second, name: "second")])
        model.cycleSession(1)
        #expect(model.selectedSessionID == Self.session.id)
        model.cycleSession(1)
        #expect(model.selectedSessionID == second)
        model.cycleSession(1)
        #expect(model.selectedSessionID == Self.session.id)
        model.cycleSession(-1)
        #expect(model.selectedSessionID == second)
    }

    @Test func cyclingReachesSessionsPastTheNinthShortcut() {
        let model = SceneModel()
        let items = (1...12).map { SidebarModel.QuickSwitchItem(id: SessionID(host: Self.host, local: "s\($0)"), name: "s\($0)") }
        model.setSessionOrder(items)
        #expect(model.quickSwitch == Array(items.prefix(9)))
        model.selectedSessionID = items[8].id
        model.cycleSession(1)
        #expect(model.selectedSessionID == items[9].id)
        model.selectedSessionID = items[0].id
        model.cycleSession(-1)
        #expect(model.selectedSessionID == items[11].id)
    }

    @Test func sessionNotFoundOnlyShowsOnceConnected() {
        let id = Self.session.id
        func detail(_ connection: DaemonStore.Connection, found: Bool = false) -> SceneModel.Detail {
            SceneModel.detail(selected: id, found: found, connection: connection)
        }
        #expect(detail(.connecting) == .connecting)
        #expect(detail(.reconnecting(attempt: 2)) == .connecting)
        #expect(detail(.versionMismatch) == .connecting)
        #expect(detail(.connected(daemonVersion: "1")) == .notFound)
        #expect(detail(.connected(daemonVersion: "1"), found: true) == .session)
        #expect(SceneModel.detail(selected: nil, found: false, connection: .connecting) == .none)
    }

    // MARK: Selected host (#158)

    static let studio = HostRef.remote("studio")
    static let review = SceneModel.TrustReview(
        status: ProjectTrustStatus(projectID: session.projectID, state: .untrusted, hash: "h", items: []))

    @Test func aWindowShowsThisMacUntilItSelectsAnotherHost() {
        let model = SceneModel()
        #expect(model.selectedHost == .local)
        model.selectHost(Self.studio)
        #expect(model.selectedHost == Self.studio)
        #expect(model.state.selectedHost == Self.studio)
        model.selectHost(.local)
        #expect(model.selectedHost == .local)
        #expect(model.state.selectedHost == nil)
    }

    @Test func switchingHostClearsTheSelectedSessionButReselectingTheSameOneKeepsIt() {
        let model = SceneModel()
        model.selectedSessionID = Self.session.id
        model.selectHost(.local)
        #expect(model.selectedSessionID == Self.session.id)
        model.selectHost(Self.studio)
        #expect(model.selectedSessionID == nil)
        model.selectedSessionID = Self.session.id
        model.selectHost(Self.studio)
        #expect(model.selectedSessionID == Self.session.id)
        model.selectHost(.local)
        #expect(model.selectedSessionID == nil)
    }

    @Test func aRemovedSelectedHostFallsBackToThisMacAndClearsTheSelection() {
        let model = SceneModel()
        model.selectHost(Self.studio)
        model.selectedSessionID = Self.session.id
        model.reconcile(withHosts: [.local, Self.studio])
        #expect(model.selectedHost == Self.studio)
        #expect(model.selectedSessionID == Self.session.id)

        model.reconcile(withHosts: [.local])
        #expect(model.selectedHost == .local)
        #expect(model.selectedSessionID == nil)
    }

    @Test func showingANotifiedSessionOnAnotherHostSwitchesTheHostThenSelectsIt() {
        let model = SceneModel()
        model.selectedSessionID = SessionID(host: Self.host, local: "other")
        model.trustReview = Self.review
        model.show(HostSession(host: Self.studio, session: Self.session.id))
        #expect(model.selectedHost == Self.studio)
        #expect(model.selectedSessionID == Self.session.id)
        // The review named This Mac's project: never left open over another host.
        #expect(model.trustReview == nil)

        // Back to This Mac, same session id (HostIDs aren't unique across Macs).
        model.show(HostSession(host: .local, session: Self.session.id))
        #expect(model.selectedHost == .local)
        #expect(model.selectedSessionID == Self.session.id)
    }

    @Test func showingASessionOnTheSameHostKeepsItsTrustReview() {
        let model = SceneModel()
        model.selectHost(Self.studio)
        model.trustReview = Self.review
        model.show(HostSession(host: Self.studio, session: Self.session.id))
        #expect(model.selectedSessionID == Self.session.id)
        #expect(model.trustReview != nil)
    }

    /// Showing a session (notification, link) only selects it; an archived one (opened from Home) reveals nothing, and
    /// a collapsed group is left to the selection's side effect (`RootView`'s `selectionAnchor`).
    @Test func showingASessionOnlySelectsIt() {
        let model = SceneModel()
        model.state.setGroup(Self.group, collapsed: true)
        var archived = Self.session
        archived.status = .archived
        model.show(HostSession(host: .local, session: archived.id))
        #expect(model.selectedSessionID == archived.id)
        #expect(model.state.isCollapsed(group: Self.group))
    }

    /// Add Project's project (`Self.session`'s).
    private static let addedProject = Project(id: session.projectID, name: "demo", path: "/tmp/demo", isGitRepository: true)

    @Test func showingAnAddedProjectSelectsItsPage() {
        let model = SceneModel()
        model.selectedSessionID = Self.session.id
        model.show(project: Self.addedProject, layout: .empty, projects: [Self.addedProject])
        #expect(model.selection == .project(Self.addedProject.id))
        #expect(model.selectedSessionID == nil)
    }

    /// Show It on the page already selected: no selection change, so `show` itself expands the hand-collapsed group.
    @Test func showingAnAddedProjectExpandsItsCollapsedGroup() {
        let model = SceneModel()
        model.selectedProjectID = Self.addedProject.id
        model.state.setGroup(Self.group, collapsed: true)
        model.show(project: Self.addedProject, layout: Self.groupedLayout, projects: [Self.addedProject])
        #expect(model.selectedProjectID == Self.addedProject.id)
        #expect(!model.state.isCollapsed(group: Self.group))
    }

    /// A project the layout doesn't group yet (its move lands later) is selected without touching collapse state.
    @Test func anAddedProjectOutsideAGroupExpandsNothing() {
        let model = SceneModel()
        model.state.setGroup(Self.group, collapsed: true)
        let loose = Project(id: ProjectID(host: Self.host, local: "loose"), name: "loose", path: "/tmp/loose", isGitRepository: true)
        model.show(project: loose, layout: Self.groupedLayout, projects: [Self.addedProject, loose])
        #expect(model.selectedProjectID == loose.id)
        #expect(model.state.isCollapsed(group: Self.group))
    }

    // MARK: Project selection (#892)

    @Test func aProjectSelectionFlagsOnlyItsHeaderAndClearsTheSession() {
        let model = SceneModel()
        model.selectedSessionID = Self.session.id
        model.selection = .project(Self.addedProject.id)
        #expect(model.isSelected(project: Self.addedProject.id))
        #expect(!model.isSelected(Self.session.id))
        #expect(model.state.selectedSession == nil)
        model.selection = .session(Self.session.id)
        #expect(!model.isSelected(project: Self.addedProject.id))
        #expect(model.isSelected(Self.session.id))
        model.selection = nil
        #expect(model.selection == nil)
        #expect(!model.isSelected(Self.session.id))
    }

    @Test func aRemovedProjectDropsItsPageAndTab() {
        let model = SceneModel()
        model.showProjectPage(Self.addedProject.id, tab: .settings)
        #expect(model.projectPageTabs[Self.addedProject.id] == .settings)
        model.projectsChanged([], sessions: [])
        #expect(model.selection == nil)
        #expect(model.projectPageTabs.isEmpty)
    }

    @Test func aKeptProjectKeepsItsPage() {
        let model = SceneModel()
        model.showProjectPage(Self.addedProject.id)
        model.projectsChanged([Self.addedProject], sessions: [])
        #expect(model.selection == .project(Self.addedProject.id))
        #expect(model.projectPageTabs[Self.addedProject.id] == .overview)
    }

    @Test func aHostSwitchClearsTheProjectPage() {
        let model = SceneModel()
        model.showProjectPage(Self.addedProject.id, tab: .settings)
        model.selectHost(.remote("h-0a1b2c3d"))
        #expect(model.selection == nil)
        #expect(model.projectPageTabs.isEmpty)
    }

    @Test func aRestoredProjectSelectionIsShown() {
        let model = SceneModel()
        let stored = ClientSceneState(selectedProject: Self.addedProject.id).encoded()
        model.restore(from: stored, knownHosts: [.local]) { _ in [] }
        #expect(model.selection == .project(Self.addedProject.id))
        #expect(model.isSelected(project: Self.addedProject.id))
    }

    @Test func theDetailShowsASelectedProjectsPage() {
        #expect(SceneModel.detail(selected: nil, found: false, connection: .connected(daemonVersion: "1"), project: Self.addedProject.id, projectFound: true) == .project)
        #expect(SceneModel.detail(selected: nil, found: false, connection: .connected(daemonVersion: "1"), project: Self.addedProject.id, projectFound: false) == .none)
        #expect(SceneModel.detail(selected: nil, found: false, connection: .connecting, project: Self.addedProject.id, projectFound: false) == .connecting)
        #expect(SceneModel.detail(
            selected: nil, found: false, connection: .connected(daemonVersion: "1"), hostState: .notAuthorized(name: "Studio"), project: Self.addedProject.id, projectFound: true
        ) == .hostUnavailable)
    }

    /// The selected session's project sits in a collapsed group: expanding by selection opens it; a top-level project
    /// changes nothing (no state write).
    @Test func expandingForASelectionOpensOnlyItsCollapsedGroup() {
        let model = SceneModel()
        let other = GroupID(host: Self.host, local: "other")
        model.state.setGroup(Self.group, collapsed: true)
        model.state.setGroup(other, collapsed: true)
        model.expandGroup(containing: Self.session, in: Self.groupedLayout, projects: [Self.addedProject])
        #expect(!model.state.isCollapsed(group: Self.group))
        #expect(model.state.isCollapsed(group: other))

        let loose = SceneModel()
        loose.state.setGroup(Self.group, collapsed: true)
        let before = loose.state
        loose.expandGroup(containing: Self.session, in: .empty, projects: [Self.addedProject])
        #expect(loose.state == before)
    }

    /// Deleting the group that holds the selected session's project: its collapse key goes, the selection stays.
    @Test func reconcilingGroupsDropsADeletedGroupsKeyAndKeepsTheSelection() {
        let model = SceneModel()
        model.selectedSessionID = Self.session.id
        model.state.setGroup(Self.group, collapsed: true)
        model.reconcile(withGroups: [Self.group])
        #expect(model.state.isCollapsed(group: Self.group))
        model.reconcile(withGroups: [])
        #expect(!model.state.isCollapsed(group: Self.group))
        #expect(model.state.collapsedGroups.isEmpty)
        #expect(model.selectedSessionID == Self.session.id)
    }

    @Test func theWindowViewsTheShownHostsSessionOnlyWhileActiveAndAvailable() {
        let id = Self.session.id
        #expect(
            SceneModel.viewed(active: true, host: Self.studio, selected: id, hostState: .none)
                == HostSession(host: Self.studio, session: id)
        )
        #expect(
            SceneModel.viewed(active: true, host: .local, selected: id, hostState: .none)
                == HostSession(host: .local, session: id)
        )
        #expect(SceneModel.viewed(active: false, host: .local, selected: id, hostState: .none) == nil)
        #expect(SceneModel.viewed(active: true, host: .local, selected: nil, hostState: .none) == nil)
        // A host that isn't connected shows its state, not the session: nothing is being looked at.
        #expect(
            SceneModel.viewed(active: true, host: Self.studio, selected: id, hostState: .offline(attempt: 1, name: "S"))
                == nil
        )
        // A host-id conflict is only a warning over the content: still viewed.
        #expect(
            SceneModel.viewed(active: true, host: Self.studio, selected: id, hostState: .hostIDConflict(name: "S"))
                == HostSession(host: Self.studio, session: id)
        )
    }

    @Test func removingAnotherHostLeavesThisMacsSelectionAlone() {
        let model = SceneModel()
        model.selectedSessionID = Self.session.id
        model.reconcile(withHosts: [.local])
        #expect(model.selectedHost == .local)
        #expect(model.selectedSessionID == Self.session.id)
    }

    @Test func selectingAnUnknownHostFallsBackToThisMacOnTheNextReconcile() {
        let model = SceneModel()
        model.selectedSessionID = Self.session.id
        model.selectHost(.remote("nope"))
        #expect(model.selectedSessionID == nil)
        model.reconcile(withHosts: [.local, Self.studio])
        #expect(model.selectedHost == .local)
    }

    @Test func restoringAStateThatNamesARemovedHostShowsThisMacWithNothingSelected() {
        var stored = ClientSceneState()
        stored.selectHost(Self.studio)
        stored.selectedSession = Self.session.id
        var asked: [HostRef] = []
        let model = SceneModel()
        model.restore(from: stored.encoded(), knownHosts: [.local]) { ref in
            asked.append(ref)
            return [Self.session]
        }
        #expect(model.selectedHost == .local)
        #expect(model.selectedSessionID == nil)
        #expect(asked == [.local])
    }

    @Test func restoringReconcilesSessionsOnlyAgainstTheSelectedHost() {
        var stored = ClientSceneState()
        stored.selectHost(Self.studio)
        stored.selectedSession = Self.session.id
        var asked: [HostRef] = []

        let kept = SceneModel()
        kept.restore(from: stored.encoded(), knownHosts: [.local, Self.studio]) { ref in
            asked.append(ref)
            return ref == Self.studio ? [Self.session] : []
        }
        #expect(asked == [Self.studio])
        #expect(kept.selectedHost == Self.studio)
        #expect(kept.selectedSessionID == Self.session.id)

        // The selected host isn't connected yet: its sessions are unknown, so the selection waits.
        let waiting = SceneModel()
        waiting.restore(from: stored.encoded(), knownHosts: [.local, Self.studio]) { _ in nil }
        #expect(waiting.selectedSessionID == Self.session.id)

        let stale = SceneModel()
        stale.restore(from: stored.encoded(), knownHosts: [.local, Self.studio]) { _ in [] }
        #expect(stale.selectedHost == Self.studio)
        #expect(stale.selectedSessionID == nil)
    }

    @Test func aTrustReviewDoesNotSurviveTheHostItWasOpenedOnBeingRemoved() {
        let model = SceneModel()
        model.selectHost(Self.studio)
        model.trustReview = Self.review
        model.reconcile(withHosts: [.local, Self.studio])
        #expect(model.trustReview != nil)
        model.reconcile(withHosts: [.local])
        #expect(model.selectedHost == .local)
        #expect(model.trustReview == nil)
    }

    /// A model with every piece of host-scoped transient state up (ids from the shown host).
    static func modelHoldingHostState() -> SceneModel {
        let model = SceneModel()
        model.selectHost(Self.studio)
        let agent = AgentID(host: Self.host, local: "a")
        var session = Self.session
        session.agents = [Agent(id: agent, conversationID: nil, previousConversationIDs: [])]
        model.trustReview = Self.review
        model.requestNewSession(in: session.projectID)
        model.editingProject = session.projectID
        model.closeConfirmation = TabCloseConfirmation(stopping: agent, in: session)
        model.confirmingArchive = SceneModel.ArchiveAsk(session: session)
        model.dirtyArchive = SceneModel.PendingArchive(session: session, refusal: ArchiveRefusal(.uncommittedChanges, session: session))
        model.childArchive = SceneModel.ChildArchive(
            session: session, flow: ArchiveFlow(sessionID: session.id),
            prompt: ChildArchivePrompt(.unfinishedChildren, parentName: session.name, children: [])
        )
        model.queuedArchive = SceneModel.QueuedArchive(
            session: session, flow: ArchiveFlow(sessionID: session.id), prompt: QueuedArchivePrompt(sessionName: session.name))
        model.mergeQueueLog = MergeQueueLogRequest(project: session.projectID, entry: "e", title: "t")
        model.confirmingAccountSwitch = SceneModel.AccountSwitch(sessionID: session.id, agentID: AgentID(host: HostID(rawValue: "h"), local: "a"), accountID: "work", accountName: "Work")
        let target = MessageTarget(rowID: "m#0", kind: .reply, text: "t", isStreaming: false, messageID: "m", forkable: true)
        if let request = ForkRequest(session: session, agentID: agent, target: target) { model.requestFork(request) }
        return model
    }

    static func holdsHostState(_ model: SceneModel) -> [Bool] {
        [
            model.trustReview != nil, model.newSessionRequest != nil, model.editingProject != nil,
            model.closeConfirmation != nil,
            model.confirmingArchive != nil, model.dirtyArchive != nil, model.confirmingAccountSwitch != nil,
            model.forkRequest != nil, model.childArchive != nil, model.queuedArchive != nil, model.mergeQueueLog != nil,
        ]
    }

    @Test func aCreateOpensOnlyWhileItsHostIsStillShown() {
        let (created, _) = Self.created()
        let model = SceneModel()
        model.didCreate(created, prompt: nil, on: .local)
        #expect(model.selectedSessionID == created.session.id)

        // A late success after the window switched host: the other host's session isn't selected.
        let late = Self.modelHoldingHostState()
        late.selectHost(.local)
        let selected = late.selectedSessionID
        late.didCreate(created, prompt: "Fix it", on: Self.studio)
        #expect(late.selectedSessionID == selected && late.selectedSessionID != created.session.id)
        #expect(late.startErrors.isEmpty && late.state.drafts.isEmpty)
    }

    @Test func aBackgroundCreateLeavesTheSelectionAndSaysWhyItsPromptFailed() {
        let error = ProtocolError(code: .accountUnavailable, message: "")
        let (created, agent) = Self.created(promptError: error)
        let model = SceneModel()
        let other = SessionID(host: Self.host, local: "other")
        model.selectedSessionID = other
        model.didCreate(Self.created().0, prompt: "Fix it", on: .local, inBackground: true)
        #expect(model.selectedSessionID == other && model.errorMessage == nil)
        model.didCreate(created, prompt: "Fix it", on: .local, inBackground: true)
        #expect(model.selectedSessionID == other)
        #expect(model.state.draft(for: agent) == "Fix it")
        #expect(model.errorMessage == ErrorMessage.text(for: error))

        // The window shows another host by then: the prompt is kept and the reason said all the same.
        let moved = Self.modelHoldingHostState()
        moved.selectHost(.local)
        moved.errorMessage = nil
        moved.didCreate(created, prompt: "Fix it", on: Self.studio, inBackground: true)
        #expect(moved.state.draft(for: agent) == "Fix it")
        #expect(moved.errorMessage == ErrorMessage.text(for: error) && moved.selectedSessionID != created.session.id)
    }

    /// #946: the row opens it; the create's later answer must not pull the window back, but still reports the prompt.
    @Test func theAnswerForAnAlreadyListedSessionLeavesTheSelectionAlone() {
        let error = ProtocolError(code: .accountUnavailable, message: "")
        let (created, agent) = Self.created(promptError: error)
        let model = SceneModel()
        model.didList(created.session, on: .local)
        #expect(model.selectedSessionID == created.session.id)
        let other = SessionID(host: Self.host, local: "other")
        model.selectedSessionID = other
        model.didCreate(created, prompt: "Fix it", on: .local)
        #expect(model.selectedSessionID == other)
        #expect(model.state.draft(for: agent) == "Fix it")
        #expect(model.startErrors[agent] == ErrorMessage.text(for: error))
    }

    @Test func aForkRequestIsTakenOnce() throws {
        let request = try #require(ForkRequest(
            session: Self.session, agentID: AgentID(host: Self.host, local: "a"),
            target: MessageTarget(rowID: "m#0", kind: .reply, text: "t", isStreaming: false, messageID: "m", forkable: true)
        ))
        let model = SceneModel()
        model.requestFork(request)
        #expect(model.takeForkRequest() == request)
        #expect(model.forkRequest == nil && model.takeForkRequest() == nil)
    }

    @Test func switchingHostClearsTheOldHostsTransientStateButReselectingTheSameKeepsIt() {
        let model = Self.modelHoldingHostState()
        model.selectHost(Self.studio)
        #expect(Self.holdsHostState(model).allSatisfy { $0 })
        model.selectHost(.local)
        #expect(Self.holdsHostState(model).allSatisfy { !$0 })
    }

    @Test func removingTheShownHostClearsItsTransientStateButReconcilingWithItKnownKeepsIt() {
        let model = Self.modelHoldingHostState()
        model.reconcile(withHosts: [.local, Self.studio])
        #expect(Self.holdsHostState(model).allSatisfy { $0 })
        model.reconcile(withHosts: [.local])
        #expect(model.selectedHost == .local)
        #expect(Self.holdsHostState(model).allSatisfy { !$0 })
    }

    @Test func aTrustReviewDoesNotSurviveSwitchingHostButSurvivesReselectingTheSame() {
        let model = SceneModel()
        model.selectHost(Self.studio)
        model.trustReview = Self.review
        model.selectHost(Self.studio)
        #expect(model.trustReview != nil)
        model.selectHost(.local)
        #expect(model.trustReview == nil)
    }

    @Test func anUnavailableHostReplacesTheDetailWhateverIsSelected() {
        let offline = HostStateModel.offline(attempt: 2, name: "Studio")
        let connected = DaemonStore.Connection.connected(daemonVersion: "1")
        #expect(SceneModel.detail(selected: nil, found: false, connection: .connecting, hostState: offline) == .hostUnavailable)
        #expect(SceneModel.detail(selected: Self.session.id, found: true, connection: connected, hostState: offline) == .hostUnavailable)
        // A host-id conflict is a warning, not a wall: the session still shows.
        let conflict = HostStateModel.hostIDConflict(name: "Studio")
        #expect(SceneModel.detail(selected: Self.session.id, found: true, connection: connected, hostState: conflict) == .session)
        #expect(SceneModel.detail(selected: Self.session.id, found: true, connection: connected, hostState: .none) == .session)
    }

    /// D1: a reconnecting remote host keeps the workspace only while one of its browser pages is on screen.
    @Test func aReconnectingHostKeepsTheWorkspaceWhileABrowserPageIsShown() {
        let reconnecting = HostStateModel.offline(attempt: 1, name: "Studio")
        let id = SessionID(host: HostID(rawValue: "h"), local: "s")
        #expect(SceneModel.detail(selected: id, found: true, connection: .reconnecting(attempt: 1), hostState: reconnecting, keepsBrowserPage: true) == .session)
        #expect(SceneModel.detail(selected: id, found: true, connection: .reconnecting(attempt: 1), hostState: reconnecting, keepsBrowserPage: false) == .hostUnavailable)
    }

    /// Edge: no page shown, the session gone, the first connect, or another state: still the host state page.
    @Test func everyOtherOfflineCaseStillShowsTheHostState() {
        let id = SessionID(host: HostID(rawValue: "h"), local: "s")
        #expect(SceneModel.detail(selected: id, found: false, connection: .reconnecting(attempt: 1), hostState: .offline(attempt: 1, name: "S"), keepsBrowserPage: true) == .hostUnavailable)
        #expect(SceneModel.detail(selected: id, found: true, connection: .connecting, hostState: .offline(attempt: 0, name: "S"), keepsBrowserPage: true) == .hostUnavailable)
        #expect(SceneModel.detail(selected: id, found: true, connection: .connected(daemonVersion: "1"), hostState: .hostKeyChanged(name: "S"), keepsBrowserPage: true) == .hostUnavailable)
        #expect(SceneModel.detail(selected: nil, found: false, connection: .reconnecting(attempt: 1), hostState: .offline(attempt: 1, name: "S"), keepsBrowserPage: true) == .hostUnavailable)
    }

    @Test func errorsReadAsSentencesNotDebugDumps() {
        let text = ErrorMessage.text(for: ProtocolError(code: .gitFailed, message: "boom"))
        #expect(text == "Git failed. (boom)")
        #expect(!ErrorMessage.text(for: ClientError.connectionClosed).contains("connectionClosed"))
    }

    @Test func aDraggedFractionAppliesUntilTheDaemonAgrees() {
        #expect(SessionWorkspaceView.localFraction(drag: nil, daemon: 0.3) == nil)
        #expect(SessionWorkspaceView.localFraction(drag: 0.5, daemon: 0.3) == 0.5)
        #expect(SessionWorkspaceView.localFraction(drag: 0.5, daemon: 0.5) == nil)
        #expect(SessionWorkspaceView.localFraction(drag: 0.5, daemon: 0.5004) == nil)
    }

    @Test func cyclingMainTabsWrapsAroundBothWays() {
        let host = Self.host
        var session = Self.session
        let agent = Surface.agent(AgentID(host: host, local: "a"))
        session.layout = SessionLayout(main: [agent, .diff])
        let model = SceneModel()
        model.cycleMainTab(1, in: session)
        #expect(model.state.selection(in: session).main == .diff)
        model.cycleMainTab(1, in: session)
        #expect(model.state.selection(in: session).main == agent)
        model.cycleMainTab(-1, in: session)
        #expect(model.state.selection(in: session).main == .diff)
    }

    @Test func aTrustReviewKeepsTheStatusItWasOpenedWith() {
        let status = ProjectTrustStatus(
            projectID: Self.session.projectID, state: .untrusted, hash: "seen",
            items: [TrustItem(file: ".percolator.json", key: "k", value: "v")]
        )
        let review = SceneModel.TrustReview(status: status)
        #expect(review.id == Self.session.projectID)
        #expect(review.status.hash == "seen")
        #expect(!review.changedWhileReviewing)
        #expect(SceneModel.TrustReview(status: status, changedWhileReviewing: true).changedWhileReviewing)
    }

    // MARK: Focus per session (#119)

    static let agent = Surface.agent(AgentID(host: host, local: "a"))
    static let termID = TerminalID(host: host, local: "t")
    static let term = Surface.terminal(termID)

    /// An agent and the diff in main, a terminal in the bottom region.
    static func workspace(_ local: String = "s", terminal: Surface = term) -> Session {
        var session = Self.session
        session.id = SessionID(host: host, local: local)
        session.layout = SessionLayout(main: [agent, .diff], bottom: [terminal])
        return session
    }

    @Test func withNoStoredFocusTheMainSelectionWantsIt() {
        let session = Self.workspace()
        let model = SceneModel()
        #expect(model.hasFocus(Self.agent, in: session))
        #expect(!model.hasFocus(.diff, in: session))
        model.state.select(.diff, in: session)
        #expect(model.hasFocus(.diff, in: session))
        #expect(!model.hasFocus(Self.agent, in: session))
    }

    @Test func aVisibleTerminalThatIsNotTheMainSelectionDoesNotStealFocus() {
        let session = Self.workspace()
        let model = SceneModel()
        #expect(!model.hasFocus(Self.term, in: session))
    }

    @Test func aStoredFocusWinsOverTheMainSelection() {
        let session = Self.workspace()
        let model = SceneModel()
        model.setFocus(Self.term, in: session)
        #expect(model.hasFocus(Self.term, in: session))
        #expect(!model.hasFocus(Self.agent, in: session))
    }

    @Test func aBottomTerminalDoesNotWantFocusWhenTheComposerWasStored() {
        let session = Self.workspace()
        let model = SceneModel()
        model.setFocus(Self.agent, in: session)
        #expect(model.hasFocus(Self.agent, in: session))
        #expect(!model.hasFocus(Self.term, in: session))
    }

    @Test func aStoredFocusOnAClosedTabFallsBackToTheMainSelection() {
        let session = Self.workspace()
        let model = SceneModel()
        model.setFocus(Self.term, in: session)
        var closed = session
        closed.layout = SessionLayout(main: [Self.agent, .diff])
        #expect(model.hasFocus(Self.agent, in: closed))
        #expect(!model.hasFocus(Self.term, in: closed))
    }

    @Test func focusSurvivesSwitchingSessionsAndEachSessionKeepsItsOwn() {
        let a = Self.workspace("a")
        let b = Self.workspace("b")
        let model = SceneModel()
        model.selectedSessionID = a.id
        model.setFocus(Self.term, in: a)
        model.selectedSessionID = b.id
        model.select(.diff, in: b)
        model.selectedSessionID = a.id
        #expect(model.hasFocus(Self.term, in: a))
        #expect(!model.hasFocus(.diff, in: a))
        #expect(model.hasFocus(.diff, in: b))
        #expect(!model.hasFocus(Self.term, in: b))
    }

    @Test func aNewlyOpenedTerminalIsSelectedAndTakesFocus() {
        let session = Self.workspace()
        let model = SceneModel()
        model.setFocus(Self.agent, in: session)
        model.didOpenTerminal(Self.termID, in: session)
        #expect(model.state.selection(in: session).bottom == Self.term)
        #expect(model.hasFocus(Self.term, in: session))
        #expect(!model.hasFocus(Self.agent, in: session))
    }

    // MARK: Tab selection records focus (#119 review)

    @Test func clickSelectingATerminalTabInMainGivesItFocus() {
        var session = Self.session
        session.layout = SessionLayout(main: [Self.agent, Self.term])
        let model = SceneModel()
        model.setFocus(Self.agent, in: session)
        model.select(Self.term, in: session)
        #expect(model.state.selection(in: session).main == Self.term)
        #expect(model.hasFocus(Self.term, in: session))
        #expect(!model.hasFocus(Self.agent, in: session))
    }

    @Test func cyclingMainTabsMovesFocusToTheNewTab() {
        let session = Self.workspace()
        let model = SceneModel()
        model.setFocus(Self.agent, in: session)
        model.cycleMainTab(1, in: session)
        #expect(model.hasFocus(.diff, in: session))
        #expect(!model.hasFocus(Self.agent, in: session))
    }

    @Test func aRememberedAgentWhileMainShowsTheDiffMakesTheDiffTheTarget() {
        let session = Self.workspace()
        let model = SceneModel()
        model.setFocus(Self.agent, in: session)
        model.state.select(.diff, in: session)
        #expect(model.hasFocus(.diff, in: session))
        #expect(!model.hasFocus(Self.agent, in: session))
    }

    @Test func aRememberedTerminalInACollapsedBottomFallsBackToTheMainSelection() {
        var session = Self.workspace()
        let model = SceneModel()
        model.setFocus(Self.term, in: session)
        session.layout?.bottomCollapsed = true
        #expect(model.hasFocus(Self.agent, in: session))
        #expect(!model.hasFocus(Self.term, in: session))
    }

    @Test func aRememberedTerminalThatIsNotTheSelectedBottomTabFallsBack() {
        var session = Self.workspace()
        let other = Surface.terminal(TerminalID(host: Self.host, local: "t2"))
        session.layout = SessionLayout(main: [Self.agent, .diff], bottom: [Self.term, other])
        let model = SceneModel()
        model.setFocus(Self.term, in: session)
        model.state.select(other, in: session)
        #expect(!model.hasFocus(Self.term, in: session))
        #expect(model.hasFocus(Self.agent, in: session))
    }

    @Test func aTerminalOpenedBeforeTheLayoutArrivesWantsFocusWhenItAppears() {
        let stale = Self.workspace(terminal: Self.term)
        var session = stale
        let opened = TerminalID(host: Self.host, local: "new")
        session.layout = SessionLayout(main: [Self.agent, .diff], bottom: [Self.term, .terminal(opened)])
        session.layout?.bottomCollapsed = true
        let model = SceneModel()
        model.setFocus(Self.agent, in: stale)
        model.willOpenTerminal(opened, in: stale)
        // The panel opens (un-collapsed) before didOpenTerminal runs: the new terminal already wants focus.
        session.layout?.bottomCollapsed = false
        #expect(model.hasFocus(.terminal(opened), in: session))
        model.didOpenTerminal(opened, in: session)
        #expect(model.hasFocus(.terminal(opened), in: session))
    }

    private static func created(promptError: ProtocolError? = nil) -> (CreatedSession, AgentID) {
        let agent = AgentID(host: host, local: "core")
        var session = Self.session
        session.agents = [Agent(id: agent, conversationID: nil, previousConversationIDs: [])]
        return (CreatedSession(session: session, promptError: promptError), agent)
    }

    @Test func aCreatedSessionIsSelectedWithNoStartError() {
        let model = SceneModel()
        let (created, agent) = Self.created()
        model.didCreate(created, prompt: "Fix it")
        #expect(model.selectedSessionID == created.session.id)
        #expect(model.startErrors.isEmpty)
        #expect(model.state.draft(for: agent) == "")
    }

    @Test func aPromptThatCouldNotStartIsSeededIntoTheDraftWithItsError() {
        let model = SceneModel()
        let error = ProtocolError(code: .accountUnavailable, message: "")
        let (created, agent) = Self.created(promptError: error)
        let prompt = "  Fix the login crash\n"
        model.didCreate(created, prompt: prompt)
        #expect(model.selectedSessionID == created.session.id)
        #expect(model.state.draft(for: agent) == prompt)
        #expect(model.startErrors[agent] == ErrorMessage.text(for: error))
        model.clearStartError(agent)
        #expect(model.startErrors[agent] == nil)
        // The draft stays until the person sends or edits it.
        #expect(model.state.draft(for: agent) == prompt)
        model.clearStartError(agent)  // clearing twice is harmless
        #expect(model.startErrors.isEmpty)
    }

    @Test func aStartErrorWithoutAPromptOrAgentSeedsNothing() {
        let model = SceneModel()
        let error = ProtocolError(code: .accountUnavailable, message: "")
        let (created, agent) = Self.created(promptError: error)
        model.didCreate(created, prompt: nil)
        #expect(model.state.draft(for: agent) == "")
        #expect(model.startErrors[agent] == ErrorMessage.text(for: error))
        var empty = created.session
        empty.agents = []
        let noAgent = CreatedSession(session: empty, promptError: error)
        let other = SceneModel()
        other.didCreate(noAgent, prompt: "Fix it")
        #expect(other.selectedSessionID == created.session.id)
        #expect(other.startErrors.isEmpty)
        #expect(other.state.drafts.isEmpty)
    }

    @Test func seedDraftKeepsTheTextAsADraft() {
        let model = SceneModel()
        let agent = AgentID(host: Self.host, local: "a")
        model.seedDraft("/ptr:issue 209", for: agent)
        #expect(model.state.draft(for: agent) == "/ptr:issue 209")
    }

    @Test func archivingASessionClearsOnlyItsAgentsStartErrors() {
        let model = SceneModel()
        let error = ProtocolError(code: .accountUnavailable, message: "")
        let (created, agent) = Self.created(promptError: error)
        let other = AgentID(host: Self.host, local: "other")
        model.didCreate(created, prompt: "Fix it")
        model.startErrors[other] = "kept"
        model.didArchive(created.session.id, project: created.session.projectID, agents: [agent]) { _ in true }
        #expect(model.startErrors == [other: "kept"])
        #expect(model.state.draft(for: agent) == "Fix it")  // drafts follow their own rules
    }

    @Test func reconcilingDropsStartErrorsOfGoneOrArchivedAgents() {
        let model = SceneModel()
        let error = ProtocolError(code: .accountUnavailable, message: "")
        let (created, agent) = Self.created(promptError: error)
        model.didCreate(created, prompt: "Fix it")
        model.reconcile(with: [created.session])
        #expect(model.startErrors[agent] != nil)
        var archived = created.session
        archived.status = .archived
        model.reconcile(with: [archived])
        #expect(model.startErrors.isEmpty)
        model.startErrors[agent] = "again"
        model.reconcile(with: [])
        #expect(model.startErrors.isEmpty)
    }

    /// The agent surface's start error and its send hook (`AgentSurfaceHost` `onSent` and the draft's `didSend` =
    /// `clearStartError`).
    @Test func theAgentTabShowsTheStartErrorAndItsSendClearsIt() {
        let model = SceneModel()
        let error = ProtocolError(code: .accountUnavailable, message: "")
        let (created, agent) = Self.created(promptError: error)
        let other = AgentID(host: Self.host, local: "other")
        #expect(model.startError(for: agent) == nil)
        model.didCreate(created, prompt: "Fix it")
        model.startErrors[other] = "kept"
        #expect(model.startError(for: agent) == ErrorMessage.text(for: error))
        model.clearStartError(agent)
        #expect(model.startErrors[agent] == nil)
        #expect(model.startError(for: agent) == nil)
        #expect(model.startErrors[other] == "kept")
        model.clearStartError(agent)  // a later send is harmless
        #expect(model.startErrors == [other: "kept"])
    }
}

/// New Session's host for `SceneModel` tests: projects only.
@MainActor final class SceneNewSessionSource: NewSessionSource {
    var projects: [Project]
    var providers: [ProviderInfo] = []
    var accounts: [Account] = []
    var defaultAccountIDs: [ProviderID: AccountID] = [:]
    var hostSettings: HostSettings?
    var usage: [AccountID: AccountUsage] = [:]
    var slashCommandUsageByProvider: [ProviderID: [String: SlashCommandUse]] = [:]
    var attachmentTransport: (any AttachmentTransport)?
    /// Awaited inside `createSession`: a test holds a create in flight here.
    var createGate: (@MainActor () async -> Void)?

    init(projects: [Project] = []) {
        self.projects = projects
    }

    func providerInfo(for id: ProviderID?) -> ProviderInfo { .unknown(id ?? .claude) }
    func settingsProvider(for id: ProviderID?) -> ProviderInfo? { nil }
    func modelCatalog(for id: ProviderID?) -> [ModelInfo] { [] }
    func slashCommands(for id: ProviderID?) -> [String] { [] }
    func slashCommandDetails(for id: ProviderID?) -> [String: SlashCommandDetail] { [:] }
    func recordSlashCommandUse(_ name: String, provider: ProviderID?) async throws {}
    func projectBranches(_ projectID: ProjectID) async throws -> ProjectBranches { ProjectBranches(branches: [], defaultBase: "main") }
    // swiftlint:disable:next function_parameter_count - the protocol's: one value per create field
    func createSession(
        projectID: ProjectID, name: String, prompt: String?, workspace: WorkspaceRequest?, accountID: AccountID?, autoName: Bool?,
        provider: ProviderID?, settings: AgentSettings?, agentID: AgentID?, attachments: [PromptAttachment]?,
        sessionID: SessionID?, workItem: WorkItem?, onListed: (@MainActor (Session) -> Void)?
    ) async throws -> CreatedSession {
        await createGate?()
        throw ProtocolError(code: .internalError, message: "not in these tests")
    }
    func createAgent(_ params: AgentCreateParams, onListed: (@MainActor (Session) -> Void)?) async throws -> CreatedSession {
        throw ProtocolError(code: .internalError, message: "not in these tests")
    }
}
