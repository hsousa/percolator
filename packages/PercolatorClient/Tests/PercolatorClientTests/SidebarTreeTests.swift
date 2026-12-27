import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #894: project rollup (count + worst state), tree-line flags, empty and collapsed projects.
@Suite(.timeLimit(.minutes(1))) struct SidebarTreeTests {
    private struct Missing: Error {}

    private static let alpha = Fixtures.project("alpha")
    private static let beta = Fixtures.project("beta")
    private static let now = Date(timeIntervalSince1970: 1_000)

    private static func session(
        _ name: String, in project: Project = alpha, status: SessionStatus = .idle, kind: PendingRequestSummary.Kind? = nil,
        limited: Bool = false, created: TimeInterval = 0
    ) -> Session {
        var session = Fixtures.session(name, in: project, status: status, created: created)
        if let kind { session.agents[0].pendingRequest = PendingRequestSummary(requestID: "r-\(name)", kind: kind, tool: "Bash", detail: "ls") }
        if limited { session.agents[0].limit = AgentLimit(kind: .session, resetsAt: now.addingTimeInterval(60)) }
        return session
    }

    private static func section(_ sessions: [Session], collapsed: Set<ProjectID> = []) -> SidebarModel.ProjectSection {
        SidebarModel(projects: [alpha], sessions: sessions, collapsedProjects: collapsed, now: now).sections[0]
    }

    // MARK: Rollup

    @Test func anEmptyProjectHasNoRowsAndNoRollup() {
        let section = Self.section([])
        #expect(section.rows.isEmpty)
        #expect(section.rollup == SidebarModel.Rollup(count: 0, needYou: 0, worst: nil))
        #expect(section.rollup.label == nil)
    }

    @Test func quietSessionsRollUpToACountOnly() {
        let rollup = Self.section([Self.session("a"), Self.session("b", status: .running)]).rollup
        #expect(rollup == SidebarModel.Rollup(count: 2, needYou: 0, worst: nil))
        #expect(rollup.label == "2")
    }

    @Test func theWorstStateWinsInOrderApprovalQuestionFailedBlocked() {
        let approval = Self.session("a", status: .waiting, kind: .approval)
        let question = Self.session("q", status: .waiting, kind: .question)
        let failed = Self.session("f", status: .stopped)
        let blocked = Self.session("b", limited: true)
        let order: [([Session], SidebarModel.Rollup.Worst)] = [
            ([blocked, failed, question, approval], .needsApproval),
            ([blocked, failed, question], .question),
            ([blocked, failed], .failed),
            ([blocked], .blocked),
        ]
        for (sessions, worst) in order { #expect(Self.section(sessions).rollup.worst == worst) }
    }

    @Test func aMissingSessionCountsAsFailed() {
        #expect(Self.section([Self.session("m", status: .missing)]).rollup.worst == .failed)
    }

    @Test func needYouCountsEverySessionInAWorstState() {
        let sessions = [
            Self.session("a", status: .waiting, kind: .approval), Self.session("f", status: .stopped), Self.session("ok"),
            Self.session("q", status: .waiting, kind: .question), Self.session("ok2"), Self.session("ok3"), Self.session("ok4"),
        ]
        let rollup = Self.section(sessions).rollup
        #expect(rollup.count == 7)
        #expect(rollup.needYou == 3)
        #expect(rollup.label == "7 · 3 need you")
    }

    @Test func oneNeedingYouReadsSingular() {
        #expect(Self.section([Self.session("a"), Self.session("f", status: .stopped)]).rollup.label == "2 · 1 needs you")
    }

    @Test func archivedSessionsAreNotCounted() {
        #expect(Self.section([Self.session("a"), Self.session("x", status: .archived)]).rollup.count == 1)
    }

    // MARK: Tree lines

    @Test func eachRowKnowsWhetherAnotherTopLevelSessionFollowsIt() {
        let section = Self.section([Self.session("a", created: 1), Self.session("b", created: 2), Self.session("c", created: 3)])
        #expect(section.rows.map(\.name) == ["a", "b", "c"])
        #expect(section.rows.map { section.hasSiblingBelow($0) } == [true, true, false])
        #expect(section.rows.map { section.isLast($0) } == [false, false, true])
    }

    @Test func anOnlySessionIsLast() {
        let section = Self.section([Self.session("only")])
        #expect(section.isLast(section.rows[0]))
        #expect(!section.hasSiblingBelow(section.rows[0]))
    }

    @Test func searchNarrowingRecomputesTheFlagsFromTheKeptRows() throws {
        let model = SidebarModel(
            projects: [Self.alpha], sessions: [Self.session("keep", created: 1), Self.session("drop", created: 2)], now: Self.now
        )
        guard case .project(let section)? = model.items(matching: "keep", branch: { _ in nil }).first else {
            throw Missing()
        }
        let kept = try #require(section.rows.first)
        #expect(section.rows.count == 1)
        #expect(section.isLast(kept))
    }

    // MARK: Collapsed projects

    @Test func aCollapsedProjectKeepsItsRollupAndFlagsItself() {
        let sessions = [Self.session("a"), Self.session("q", status: .waiting, kind: .question)]
        let section = Self.section(sessions, collapsed: [Self.alpha.id])
        #expect(section.isCollapsed)
        #expect(section.rollup.count == 2)
        #expect(section.rollup.worst == .question)
        #expect(!Self.section(sessions).isCollapsed)
    }

    @Test func aCollapsedProjectsSessionsAreSkippedByQuickSwitch() {
        let model = SidebarModel(
            projects: [Self.alpha, Self.beta], sessions: [Self.session("a"), Self.session("b", in: Self.beta)],
            collapsedProjects: [Self.alpha.id], now: Self.now
        )
        #expect(model.quickSwitch.map(\.name) == ["b"])
    }

    @Test func collapsingAProjectEntersTheModelsEquality() {
        let sessions = [Self.session("a")]
        let open = SidebarModel(projects: [Self.alpha], sessions: sessions, now: Self.now)
        let closed = SidebarModel(projects: [Self.alpha], sessions: sessions, collapsedProjects: [Self.alpha.id], now: Self.now)
        #expect(open != closed)
    }
}

@Suite(.timeLimit(.minutes(1))) struct ClientSceneStateProjectCollapseTests {
    private let a = ProjectID(host: HostID(rawValue: "h"), local: "a")
    private let b = ProjectID(host: HostID(rawValue: "h"), local: "b")

    @Test func collapseIsPerClientAndToggles() {
        var state = ClientSceneState()
        #expect(!state.isCollapsed(project: a))
        state.setProject(a, collapsed: true)
        #expect(state.isCollapsed(project: a))
        #expect(state.collapsedProjectIDs == [a])
        state.setProject(a, collapsed: false)
        #expect(state.collapsedProjectIDs.isEmpty)
    }

    @Test func aRemovedProjectsCollapseKeyIsDropped() {
        var state = ClientSceneState()
        state.setProject(a, collapsed: true)
        state.setProject(b, collapsed: true)
        let kept = state.reconciled(withProjects: [Project(id: b, name: "b", path: "/b", isGitRepository: false)])
        #expect(kept.collapsedProjectIDs == [b])
    }

    @Test func collapsedProjectsSurviveEncodingAndAnOlderStateDecodesWithNone() throws {
        var state = ClientSceneState()
        state.setProject(a, collapsed: true)
        let decoded = try JSONDecoder().decode(ClientSceneState.self, from: JSONEncoder().encode(state))
        #expect(decoded.collapsedProjectIDs == [a])
        let older = try JSONDecoder().decode(ClientSceneState.self, from: Data("{}".utf8))
        #expect(older.collapsedProjectIDs.isEmpty)
    }

    @Test func selectingAProjectPageDoesNotChangeCollapse() {
        var state = ClientSceneState()
        state.setProject(a, collapsed: true)
        state.selectedProject = a
        #expect(state.isCollapsed(project: a))
    }

    @Test func showingASessionExpandsItsCollapsedProject() {
        let project = Fixtures.project("alpha")
        let session = Fixtures.session("s", in: project)
        var state = ClientSceneState()
        state.setProject(project.id, collapsed: true)
        state.expandGroup(containing: session, in: .empty, projects: [project])
        #expect(!state.isCollapsed(project: project.id))
    }

    @Test func theShownSessionAnchorChangesWithTheSelectionAndWhenTheSessionArrives() {
        let first = SessionID(host: HostID(rawValue: "h"), local: "first")
        let second = SessionID(host: HostID(rawValue: "h"), local: "second")
        let waiting = ShownSessionAnchor(selected: first) { _ in false }
        let arrived = ShownSessionAnchor(selected: first) { $0 == first }
        #expect(waiting.session == first)
        #expect(!waiting.resolved)
        #expect(arrived.resolved)
        #expect(waiting != arrived)
        #expect(arrived != ShownSessionAnchor(selected: second) { _ in true })
        // Unchanged while the selection is: collapsing its project again stays.
        #expect(arrived == ShownSessionAnchor(selected: first) { _ in true })
        #expect(!ShownSessionAnchor(selected: nil) { _ in true }.resolved)
    }

    /// #892, #1636: a project's page or workspace, however it was selected, is never hidden in a collapsed group.
    @Test func theShownProjectAnchorChangesWithTheSelectionAndWhenItJoinsAGroup() {
        let group = GroupID(host: HostID(rawValue: "h"), local: "g")
        let grouped = SidebarLayout(entries: [.group(SidebarGroup(id: group, name: "G", projectIDs: [a])), .project(b)])
        let shown = ShownProjectAnchor(selected: a, in: grouped)
        #expect(shown.project == a && shown.group == group)
        #expect(ShownProjectAnchor(selected: b, in: grouped).group == nil)
        #expect(ShownProjectAnchor(selected: a, in: SidebarLayout(entries: [.project(a), .project(b)])) != shown)
        #expect(ShownProjectAnchor(selected: nil, in: grouped).group == nil)
    }

    @Test func restoringKeepsCollapseKeysOfLiveProjectsAndDropsRemovedOnes() throws {
        var state = ClientSceneState()
        state.selectHost(.remote("studio"))
        state.setProject(a, collapsed: true)
        state.setProject(b, collapsed: true)
        let restored = try #require(ClientSceneState(encoded: state.encoded()))
            .reconciled(withHosts: [.remote("studio")])
            .reconciled(withProjects: [Project(id: a, name: "a", path: "/a", isGitRepository: false)])
        #expect(restored.collapsedProjectIDs == [a])
    }
}
