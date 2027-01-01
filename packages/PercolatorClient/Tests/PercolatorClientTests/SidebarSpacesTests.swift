import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1579 (ADR 0060): a window's spaces: which one it shows, what it selected in each, and what the sidebar lists.
@Suite(.timeLimit(.minutes(1))) struct SidebarSpacesTests {
    static let a = Fixtures.project("a"), b = Fixtures.project("b"), c = Fixtures.project("c")
    static let sa = Fixtures.session("sa", in: a), sb = Fixtures.session("sb", in: b), sc = Fixtures.session("sc", in: c)
    static let sessions = [sa, sb, sc]
    static let home = SpaceID(host: Fixtures.host, local: "home"), work = SpaceID(host: Fixtures.host, local: "work")
    static let play = SpaceID(host: Fixtures.host, local: "play")
    static let group = GroupID(host: Fixtures.host, local: "g")

    /// Home: a; Work: G[b], c; Play: empty.
    static let layout = SidebarLayout(
        entries: [.project(a.id), .group(SidebarGroup(id: group, name: "G", projectIDs: [b.id], space: work)), .project(c.id)],
        spaces: [SidebarSpace(id: home, name: "Home"), SidebarSpace(id: work, name: "Work"), SidebarSpace(id: play, name: "Play")],
        projectSpaces: [a.id: home, c.id: work]
    )

    static func project(_ id: SessionID) -> ProjectID? { sessions.first { $0.id == id }?.projectID }

    /// A window that selected each of `selections` in turn.
    static func window(_ selections: SceneSelection?..., host: HostRef? = nil) -> ClientSceneState {
        var state = ClientSceneState(selectedHost: host)
        for selection in selections {
            state.selection = selection
            state.showSpaceOfSelection(in: layout, project: project)
        }
        return state
    }

    static func show(_ space: SpaceID, in state: inout ClientSceneState, isLive: (SceneSelection) -> Bool = { _ in true }) {
        state.showSpace(space, in: layout, project: project, isLive: isLive)
    }

    // MARK: The shown space

    @Test func aWindowShowsTheFirstSpaceUntilOneIsChosen() {
        var state = ClientSceneState()
        #expect(state.shownSpace(in: Self.layout) == Self.home)
        Self.show(Self.play, in: &state)
        #expect(state.shownSpace(in: Self.layout) == Self.play)
        #expect(state.shownSpace(in: .empty) == nil, "a daemon without spaces")
        Self.show(SpaceID(host: Fixtures.host, local: "ghost"), in: &state)
        #expect(state.shownSpace(in: Self.layout) == Self.play)
    }

    /// #1581: a swipe or a mouse button goes one space on and stops at the ends.
    @Test func theAdjacentSpaceStopsAtTheEnds() {
        var state = ClientSceneState()
        #expect(state.adjacentSpace(1, in: Self.layout) == Self.work, "from the first, though none was picked")
        #expect(state.adjacentSpace(-1, in: Self.layout) == nil)
        Self.show(Self.work, in: &state)
        #expect(state.adjacentSpace(-1, in: Self.layout) == Self.home)
        #expect(state.adjacentSpace(1, in: Self.layout) == Self.play)
        Self.show(Self.play, in: &state)
        #expect(state.adjacentSpace(1, in: Self.layout) == nil)
        #expect(state.adjacentSpace(1, in: .empty) == nil, "a daemon without spaces")
    }

    @Test func selectingASessionOrProjectShowsItsSpace() {
        #expect(Self.window(.session(Self.sb.id)).shownSpace(in: Self.layout) == Self.work)
        #expect(Self.window(.project(Self.c.id)).shownSpace(in: Self.layout) == Self.work)
        #expect(Self.window(.project(Self.c.id), .session(Self.sa.id)).shownSpace(in: Self.layout) == Self.home)
        // Nothing selected, or a session the mirror doesn't have: the space stays.
        #expect(Self.window(.project(Self.c.id), nil).shownSpace(in: Self.layout) == Self.work)
        #expect(Self.window(.project(Self.c.id), .session(SessionID(host: Fixtures.host, local: "x"))).shownSpace(in: Self.layout) == Self.work)
    }

    @Test func aSpaceComesBackWithWhatWasLastSelectedInIt() {
        var state = Self.window(.session(Self.sb.id), .project(Self.c.id), .session(Self.sa.id))
        Self.show(Self.work, in: &state)
        #expect(state.selection == .project(Self.c.id))
        Self.show(Self.home, in: &state)
        #expect(state.selection == .session(Self.sa.id))
        Self.show(Self.play, in: &state)
        #expect(state.selection == nil, "nothing was selected there yet")
        #expect(state.shownSpace(in: Self.layout) == Self.play)
        #expect(state.canGoBack)
    }

    /// Compact width: a selection would cover the list with its detail.
    @Test func showingASpaceWithoutRestoringSelectsNothingAndStillRemembers() {
        var state = Self.window(.session(Self.sb.id), .session(Self.sa.id))
        state.showSpace(Self.work, in: Self.layout, restoring: false, project: Self.project) { _ in true }
        #expect(state.selection == nil)
        #expect(state.shownSpace(in: Self.layout) == Self.work)
        Self.show(Self.home, in: &state)
        #expect(state.selection == .session(Self.sa.id))
        Self.show(Self.work, in: &state)
        #expect(state.selection == .session(Self.sb.id), "a wider window still brings it back")
        state.showSpace(Self.work, in: Self.layout, restoring: false, project: Self.project) { _ in true }
        #expect(state.selection == .session(Self.sb.id), "one already in it stays")
    }

    @Test func aNewProjectGoesToItsGroupsSpaceElseTheShownOne() {
        var state = ClientSceneState()
        Self.show(Self.play, in: &state)
        #expect(state.spaceForNewProject(in: nil, layout: Self.layout) == Self.play)
        #expect(state.spaceForNewProject(in: Self.group, layout: Self.layout) == Self.work)
        #expect(state.spaceForNewProject(in: GroupID(host: Fixtures.host, local: "gone"), layout: Self.layout) == Self.play)
        #expect(state.spaceForNewProject(in: nil, layout: .empty) == nil)
    }

    /// #1725: joining the group would move the project back out of the space the person picked.
    @Test func aProjectAddedFromAGroupJoinsItOnlyInTheGroupsSpace() {
        func joined(_ group: GroupID?, _ space: SpaceID?) -> GroupID? {
            ClientSceneState.groupForNewProject(group, space: space, layout: Self.layout)
        }
        #expect(joined(Self.group, Self.work) == Self.group)
        #expect(joined(Self.group, nil) == Self.group, "a daemon without spaces")
        #expect(joined(Self.group, Self.play) == nil)
        #expect(joined(GroupID(host: Fixtures.host, local: "gone"), Self.work) == nil)
        #expect(joined(nil, Self.work) == nil)
    }

    @Test func showingTheShownSpaceKeepsTheSelection() {
        var state = Self.window(.session(Self.sb.id))
        state.selection = .project(Self.b.id)
        Self.show(Self.work, in: &state)
        #expect(state.selection == .project(Self.b.id))
    }

    /// `layout` with project c moved to Play.
    static var movedLayout: SidebarLayout {
        var result = layout
        result.projectSpaces[c.id] = play
        return result
    }

    @Test func pickingTheSpaceTheOpenSessionIsInKeepsItOpen() {
        var state = Self.window(.session(Self.sc.id))
        state.showSpace(Self.play, in: Self.movedLayout, project: Self.project) { _ in true }
        #expect(state.selection == .session(Self.sc.id))
        state.showSpace(Self.home, in: Self.movedLayout, project: Self.project) { _ in true }
        state.showSpace(Self.play, in: Self.movedLayout, project: Self.project) { _ in true }
        #expect(state.selection == .session(Self.sc.id), "it is that space's last one now")
    }

    @Test func aGoneOrMovedLastSelectionIsNotRestored() {
        var gone = Self.window(.session(Self.sb.id), .session(Self.sa.id))
        Self.show(Self.work, in: &gone) { $0 != .session(Self.sb.id) }
        #expect(gone.selection == nil)
        // Its project is in another space now.
        var moved = Self.window(.project(Self.c.id), .session(Self.sa.id))
        var layout = Self.layout
        layout.projectSpaces[Self.c.id] = Self.play
        moved.showSpace(Self.work, in: layout, project: Self.project) { _ in true }
        #expect(moved.selection == nil)
        #expect(moved.shownSpace(in: layout) == Self.work)
    }

    // MARK: Storage

    @Test func theSpacesRoundTripAndABadOneDropsAlone() throws {
        let state = Self.window(.session(Self.sb.id), .session(Self.sa.id))
        #expect(!state.shownSpaces.isEmpty && state.spaceSelections.count == 2)
        #expect(ClientSceneState(encoded: state.encoded()) == state)
        let hostile = #"{"drafts":{"h:a":"hi"},"shownSpaces":{"local":"h:w","x":7},"spaceSelections":{"local\nh:w":{"later":1}}}"#
        let decoded = try #require(ClientSceneState(encoded: hostile))
        #expect(decoded.shownSpaces == ["local": SpaceID(host: HostID(rawValue: "h"), local: "w")])
        #expect(decoded.spaceSelections.isEmpty && decoded.drafts == ["h:a": "hi"])
        let garbled = try #require(ClientSceneState(encoded: #"{"drafts":{"h:a":"hi"},"shownSpaces":3,"spaceSelections":[]}"#))
        #expect(garbled.shownSpaces.isEmpty && garbled.spaceSelections.isEmpty && garbled.drafts == ["h:a": "hi"])
    }

    @Test func eachHostKeepsItsOwnSpace() {
        let remote = HostRef.remote("r1")
        var state = Self.window(.project(Self.c.id))
        state.selectHost(remote)
        #expect(state.shownSpace(in: Self.layout) == Self.home)
        Self.show(Self.play, in: &state)
        state.selectHost(.local)
        #expect(state.shownSpace(in: Self.layout) == Self.work)
        // A removed host's keys go; the other's stay.
        let kept = state.reconciled(withHosts: [])
        #expect(kept.shownSpaces == ["local": Self.work])
        #expect(kept.spaceSelections.count == 1)
    }

    // MARK: Reconciling

    /// `layout` after deleting `space` into `target`, as the daemon answers it.
    static func deleting(_ space: SpaceID, into target: SpaceID) -> SidebarLayout {
        var result = layout
        result.spaces.removeAll { $0.id == space }
        result.entries = layout.entries.map { entry in
            guard case .group(var group) = entry, group.space == space else { return entry }
            group.space = target
            return .group(group)
        }
        result.projectSpaces = layout.projectSpaces.mapValues { $0 == space ? target : $0 }
        return result
    }

    @Test func aDeletedSpaceFallsBackToWhereItsProjectsWent() {
        var state = Self.window(.session(Self.sa.id), .session(Self.sb.id))
        state.selection = nil
        let layout = Self.deleting(Self.work, into: Self.play)
        let after = state.reconciled(withSpacesOf: layout, was: Self.layout, project: Self.project)
        #expect(after.shownSpace(in: layout) == Self.play)
        #expect(after.spaceSelections.count == 1, "the deleted space's last selection goes with it")
        // The window showing another space stays there.
        let elsewhere = Self.window(.session(Self.sb.id), .session(Self.sa.id)).reconciled(withSpacesOf: layout, was: Self.layout, project: Self.project)
        #expect(elsewhere.shownSpace(in: layout) == Self.home)
        #expect(elsewhere.selection == .session(Self.sa.id))
    }

    /// Deleted while this window was away (relaunch): there is no older layout to compare with.
    @Test func aSpaceDeletedMeanwhileFallsBackToTheSelectionsSpaceElseTheFirst() {
        let layout = Self.deleting(Self.work, into: Self.play)
        let selected = Self.window(.session(Self.sb.id)).reconciled(withSpacesOf: layout, was: nil, project: Self.project)
        #expect(selected.shownSpace(in: layout) == Self.play)
        #expect(selected.selection == .session(Self.sb.id))
        let nothing = Self.window(.session(Self.sb.id), nil).reconciled(withSpacesOf: layout, was: nil, project: Self.project)
        #expect(nothing.shownSpace(in: layout) == Self.home)
    }

    @Test func anEmptyDeletedSpaceFallsBackToItsNeighbour() {
        var state = ClientSceneState()
        Self.show(Self.play, in: &state)
        let layout = Self.deleting(Self.play, into: Self.home)
        #expect(state.reconciled(withSpacesOf: layout, was: Self.layout, project: Self.project).shownSpace(in: layout) == Self.work)
    }

    /// The sidebar always lists what is open: its project moved to another space (here or by another client), or only
    /// became known with this layout.
    @Test func theShownSpaceFollowsTheOpenSessionsProject() {
        let moved = Self.window(.session(Self.sc.id)).reconciled(withSpacesOf: Self.movedLayout, was: Self.layout, project: Self.project)
        #expect(moved.shownSpace(in: Self.movedLayout) == Self.play)
        #expect(moved.selection == .session(Self.sc.id))
        var before = Self.layout
        before.entries.removeAll { $0 == .project(Self.c.id) }
        var added = ClientSceneState()
        added.selection = .project(Self.c.id)
        added.showSpaceOfSelection(in: before, project: Self.project)
        #expect(added.shownSpace(in: before) == Self.home)
        #expect(added.reconciled(withSpacesOf: Self.layout, was: before, project: Self.project).shownSpace(in: Self.layout) == Self.work)
    }

    /// The first space is only what a window shows until it picks one: another moved before it doesn't switch the window.
    @Test func reorderingSpacesKeepsTheShownOne() {
        var layout = Self.layout
        layout.spaces.swapAt(0, 1)
        let after = ClientSceneState().reconciled(withSpacesOf: layout, was: Self.layout, project: Self.project)
        #expect(after.shownSpace(in: layout) == Self.home)
    }

    /// A daemon without spaces (older, or no layout yet) says nothing about them.
    @Test func aLayoutWithoutSpacesForgetsNothing() {
        let state = Self.window(.session(Self.sb.id))
        #expect(state.reconciled(withSpacesOf: .empty, was: Self.layout, project: Self.project) == state)
    }

    @Test func goneSessionsAndProjectsLeaveTheShownHostsSpacesOnly() {
        var state = Self.window(.session(Self.sb.id), .project(Self.a.id))
        state.selectHost(.remote("r1"))
        state.selection = .session(Self.sa.id)
        state.showSpaceOfSelection(in: Self.layout, project: Self.project)
        #expect(state.reconciled(with: []).reconciled(withProjects: []).spaceSelections.count == 2, "This Mac's stay")
        state.selectHost(.local)
        #expect(Set(state.reconciled(with: []).spaceSelections.values) == [.project(Self.a.id), .session(Self.sa.id)])
        #expect(Set(state.reconciled(withProjects: []).spaceSelections.values) == [.session(Self.sb.id), .session(Self.sa.id)])
    }

    // MARK: The list

    @Test func theModelListsOnlyTheShownSpace() {
        let projects = [Self.a, Self.b, Self.c]
        var waiting = Self.sa
        waiting.status = .waiting
        let sessions = [waiting, Self.sb, Self.sc]
        let work = SidebarModel(projects: projects, sessions: sessions, layout: Self.layout, space: Self.work)
        #expect(work.sections.map(\.id) == [Self.b.id, Self.c.id])
        #expect(work.items.first?.id == .group(Self.group))
        #expect(work.quickSwitchOrder == [Self.sb.id, Self.sc.id])
        #expect(work.waitingCount == 1, "the host's count, not the space's")
        #expect(SidebarModel(projects: projects, sessions: sessions, layout: Self.layout, space: Self.play).items.isEmpty)
        #expect(SidebarModel(projects: projects, sessions: sessions, layout: Self.layout).sections.count == 3)
    }

    // MARK: Moves

    @Test func movingToASpaceAppendsThere() {
        #expect(SidebarReorder.ops(moveProject: Self.a.id, toSpace: Self.work, in: Self.layout)
            == [.moveProject(Self.a.id, group: nil, index: 2, space: Self.work)])
        #expect(SidebarReorder.ops(moveProject: Self.b.id, toSpace: Self.play, in: Self.layout)
            == [.moveProject(Self.b.id, group: nil, index: 0, space: Self.play)])
        #expect(SidebarReorder.ops(moveGroup: Self.group, toSpace: Self.home, in: Self.layout) == [.moveGroup(Self.group, index: 1, space: Self.home)])
        // Already there (a group's project is in the group's space), or unknown.
        #expect(SidebarReorder.ops(moveProject: Self.b.id, toSpace: Self.work, in: Self.layout).isEmpty)
        #expect(SidebarReorder.ops(moveGroup: Self.group, toSpace: Self.work, in: Self.layout).isEmpty)
        let ghost = SpaceID(host: Fixtures.host, local: "ghost")
        #expect(SidebarReorder.ops(moveProject: Self.a.id, toSpace: ghost, in: Self.layout).isEmpty)
        #expect(SidebarReorder.ops(moveProject: Fixtures.project("x").id, toSpace: Self.work, in: Self.layout).isEmpty)
    }

    @Test func aSpaceIsReorderedBeforeAnother() {
        #expect(SidebarReorder.ops(moveSpace: Self.play, before: Self.home, in: Self.layout) == [.moveSpace(Self.play, index: 0)])
        #expect(SidebarReorder.ops(moveSpace: Self.home, before: Self.play, in: Self.layout) == [.moveSpace(Self.home, index: 1)])
        #expect(SidebarReorder.ops(moveSpace: Self.home, before: nil, in: Self.layout) == [.moveSpace(Self.home, index: 2)])
        #expect(SidebarReorder.ops(moveSpace: Self.home, before: Self.work, in: Self.layout).isEmpty)
        #expect(SidebarReorder.ops(moveSpace: Self.home, before: Self.home, in: Self.layout).isEmpty)
    }

    // MARK: Counts

    @Test func waitingAndUnreadCountPerSpaceByTheHostsRule() {
        var waiting = Self.sa, unread = Self.sb, alsoWaiting = Self.sc
        waiting.status = .waiting
        unread.agents[0].unread = true
        alsoWaiting.status = .waiting
        let stray = { var session = Fixtures.session("new", in: Fixtures.project("new")); session.status = .waiting; return session }()
        let badges = [waiting, unread, alsoWaiting, stray].map(SessionBadgeFacts.init)
        #expect(HostActivity.bySpace(badges, in: Self.layout, now: Date()) == [
            Self.home: HostActivity(waiting: 2, unread: 0), Self.work: HostActivity(waiting: 1, unread: 1)
        ], "a project the layout doesn't have yet counts in the first space, where it will show")
        #expect(HostActivity.bySpace(badges, in: .empty, now: Date()).isEmpty)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreSpacesTests {
    private func connect(_ link: ScriptedLink) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test func anOlderDaemonHasNoSpaces() async {
        var welcome = Fixtures.welcome()
        #expect(!DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper).supportsSpaces)
        let current = await connect(ScriptedLink(welcome: welcome))
        #expect(current.supportsSpaces)
        await current.stop()
        welcome.protocolVersion = ProtocolVersion.spaces - 1
        let older = await connect(ScriptedLink(welcome: welcome))
        #expect(!older.supportsSpaces)
        await older.stop()
    }

    /// #1725
    @Test func aPlacementOnAStoreOffersItsSpacesAndAsksItsDaemon() async {
        let directory = HostDirectory(path: "/h/Work", home: "/h", parent: "/h", entries: [], places: [], projectFolders: [])
        var welcome = Fixtures.welcome(sidebar: SidebarSpacesTests.layout)
        let link = ScriptedLink(welcome: welcome) { _ in .hostDirectory(directory) }
        let store = await connect(link)
        let placement = ProjectPlacement(store: store) { SidebarSpacesTests.work }
        #expect(placement.choices.map(\.name) == ["Home", "Work", "Play"])
        await placement.loadLocation()
        #expect(placement.location == "/h/Work")
        #expect(link.intents == [.hostBrowse(HostBrowseParams(space: SidebarSpacesTests.work))])
        await store.stop()
        welcome.protocolVersion = ProtocolVersion.spaces - 1
        let older = await connect(ScriptedLink(welcome: welcome))
        #expect(ProjectPlacement(store: older) { nil }.choices.isEmpty)
        await older.stop()
    }

    @Test func aNewSpaceGetsAnIDOfTheHostAndGoesLast() async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome(sidebar: SidebarSpacesTests.layout)) { _ in .sidebarLayout(.empty) }
        let store = await connect(link)
        let id = try await store.createSpace(name: "New", icon: .symbol("star"), color: .pink)
        #expect(id.host == Fixtures.host)
        #expect(link.intents == [.sidebarApply(SidebarApplyParams(ops: [.createSpace(id, name: "New", icon: .symbol("star"), color: .pink, index: 3)]))])
        await store.stop()
        await #expect(throws: ClientError.connectionClosed) {
            try await DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper).createSpace(name: "x", icon: .letter, color: .blue)
        }
    }

    @Test func aGroupAndAProjectAreAddedToTheNamedSpace() async throws {
        let project = Fixtures.project("a")
        let link = ScriptedLink(welcome: Fixtures.welcome(sidebar: SidebarSpacesTests.layout)) { request in
            if case .projectAdd = request { .project(project) } else { .sidebarLayout(.empty) }
        }
        let store = await connect(link)
        let work = SidebarSpacesTests.work
        let id = try await store.createGroup(name: "N", in: work)
        #expect(link.intents.last == .sidebarApply(SidebarApplyParams(ops: [.createGroup(id, name: "N", index: 2, projectIDs: [], space: work)])))
        _ = try await store.addProject(path: "/x", space: work)
        #expect(link.intents.last == .projectAdd(ProjectAddParams(path: "/x", space: work)))
        await store.stop()
    }
}
