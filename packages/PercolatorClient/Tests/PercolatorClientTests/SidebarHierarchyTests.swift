import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #704: nested child rows, parent rollup, cross-project children, collapse, detach drop rule.
@Suite(.timeLimit(.minutes(1))) struct SidebarHierarchyTests {
    private static let alpha = Fixtures.project("alpha")
    private static let beta = Fixtures.project("beta")
    private static let now = Date(timeIntervalSince1970: 1_000)

    private static func id(_ name: String) -> SessionID { SessionID(host: Fixtures.host, local: "s-\(name)") }

    private static func session(
        _ name: String, in project: Project = alpha, parent: String? = nil, status: SessionStatus = .idle, created: TimeInterval = 0,
        kind: PendingRequestSummary.Kind? = nil, outcome: SessionOutcomeState? = nil, plan: SpawnPlan? = nil
    ) -> Session {
        var session = Fixtures.session(name, in: project, status: status, created: created)
        session.parentID = parent.map(id)
        session.plan = plan
        if let kind { session.agents[0].pendingRequest = PendingRequestSummary(requestID: "r-\(name)", kind: kind, tool: "Bash", detail: "ls") }
        if let outcome { session.agents[0].outcome = SessionOutcome(state: outcome, summary: "s", at: now) }
        return session
    }

    private static func model(
        _ sessions: [Session], collapsedParents: Set<SessionID> = [], layout: SidebarLayout = .empty
    ) -> SidebarModel {
        SidebarModel(
            projects: [alpha, beta], sessions: sessions, layout: layout, collapsedParents: collapsedParents, now: now
        )
    }

    private static func alphaSection(_ sessions: [Session], collapsedParents: Set<SessionID> = []) -> SidebarModel.ProjectSection {
        model(sessions, collapsedParents: collapsedParents).sections[0]
    }

    // MARK: Nesting

    @Test func childrenFollowTheirParentInTheSidebarOrder() {
        let section = Self.alphaSection([
            Self.session("p", created: 1), Self.session("x", created: 2), Self.session("c1", parent: "p", created: 3),
            Self.session("c2", parent: "p", created: 4), Self.session("y", created: 5),
        ])
        #expect(section.rows.map(\.name) == ["p", "c1", "c2", "x", "y"])
        #expect(section.rows.map(\.isNested) == [false, true, true, false, false])
    }

    @Test func aChildRowKnowsItsParentsName() {
        let section = Self.alphaSection([Self.session("p"), Self.session("c", parent: "p", created: 1)])
        #expect(section.rows[1].parentName == "p")
        #expect(section.rows[0].parentName == nil)
    }

    @Test func treeFlagsFollowTheRun() {
        let section = Self.alphaSection([
            Self.session("p", created: 1), Self.session("c1", parent: "p", created: 2), Self.session("c2", parent: "p", created: 3),
            Self.session("x", created: 4),
        ])
        let rows = section.rows
        #expect(rows.map { section.hasSiblingBelow($0) } == [true, true, false, false])
        #expect(rows.map { section.isLast($0) } == [false, false, true, true])
    }

    @Test func aParentThatIsTheLastTopLevelRowIsLastEvenWithChildren() {
        let section = Self.alphaSection([Self.session("p", created: 1), Self.session("c", parent: "p", created: 2)])
        #expect(section.isLast(section.rows[0]))
        #expect(section.isLast(section.rows[1]))
    }

    @Test func aChildWhoseParentIsArchivedIsAnOrdinaryTopLevelRow() {
        let section = Self.alphaSection([Self.session("p", status: .archived), Self.session("c", parent: "p", created: 1)])
        #expect(section.rows.map(\.name) == ["c"])
        #expect(!section.rows[0].isNested)
        #expect(section.rows[0].parentName == nil)
    }

    @Test func aChildWhoseParentIsGoneIsAnOrdinaryTopLevelRow() {
        let section = Self.alphaSection([Self.session("c", parent: "nobody")])
        #expect(!section.rows[0].isNested)
        #expect(section.rows[0].crossProjectParent == nil)
    }

    @Test func aSessionNamingItselfAsParentIsTopLevel() {
        let section = Self.alphaSection([Self.session("a", parent: "a")])
        #expect(section.rows.map(\.name) == ["a"])
        #expect(!section.rows[0].isNested)
    }

    @Test func aGrandchildIsShownTopLevel() {
        // Depth is one (ADR 0012): a stored deeper chain never nests twice.
        let section = Self.alphaSection([
            Self.session("p", created: 1), Self.session("c", parent: "p", created: 2), Self.session("g", parent: "c", created: 3),
        ])
        #expect(section.rows.map(\.name) == ["p", "c", "g"])
        #expect(section.rows.map(\.isNested) == [false, true, false])
    }

    @Test func aChildInAnotherProjectStaysTopLevelWithAMarker() {
        let model = Self.model([Self.session("p", created: 1), Self.session("c", in: Self.beta, parent: "p", created: 2)])
        let child = model.sections[1].rows[0]
        #expect(!child.isNested)
        #expect(child.crossProjectParent == .init(id: Self.id("p"), name: "p", projectName: "alpha"))
        #expect(child.parentName == "p")
        #expect(model.sections[0].rows[0].children == nil)
    }

    @Test func aCrossProjectParentsStateReachesTheChildsMarker() {
        let child = Self.session("c", in: Self.beta, parent: "p", created: 2)
        func marker(_ parent: Session) -> SidebarModel.CrossProjectParent? {
            Self.model([parent, child]).sections[1].rows[0].crossProjectParent
        }
        #expect(marker(Self.session("p", status: .running))?.glyph == .working)
        let failed = marker(Self.session("p", outcome: .failed))
        #expect(failed?.glyph == .failed)
        #expect(failed?.outcome?.summary == "s")
        // An archived parent can't be opened from the sidebar: no marker.
        #expect(marker(Self.session("p", status: .archived)) == nil)
    }

    @Test func childOrderFollowsTheManualOrder() {
        let sessions = [
            Self.session("p", created: 1), Self.session("c1", parent: "p", created: 2), Self.session("c2", parent: "p", created: 3),
        ]
        let layout = SidebarLayout(entries: [], sessionOrder: [Self.alpha.id: [Self.id("c2"), Self.id("p"), Self.id("c1")]])
        #expect(Self.model(sessions, layout: layout).sections[0].rows.map(\.name) == ["p", "c2", "c1"])
    }

    @Test func theRunMovesWithItsParent() {
        let sessions = [
            Self.session("p", created: 1), Self.session("c", parent: "p", created: 2), Self.session("x", created: 3),
        ]
        let layout = SidebarLayout(entries: [], sessionOrder: [Self.alpha.id: [Self.id("x"), Self.id("p"), Self.id("c")]])
        #expect(Self.model(sessions, layout: layout).sections[0].rows.map(\.name) == ["x", "p", "c"])
    }

    @Test func quickSwitchListsChildrenInDisplayOrder() {
        let model = Self.model([
            Self.session("p", created: 1), Self.session("x", created: 2), Self.session("c", parent: "p", created: 3),
        ])
        #expect(model.quickSwitch.map(\.name) == ["p", "c", "x"])
    }

    // MARK: Rollup and collapse

    @Test func aParentCarriesItsChildrenRollup() {
        let section = Self.alphaSection([
            Self.session("p", created: 1), Self.session("c1", parent: "p", status: .waiting, created: 2, kind: .approval),
            Self.session("c2", parent: "p", created: 3), Self.session("c3", parent: "p", status: .stopped, created: 4),
        ])
        let rollup = section.rows[0].children
        #expect(rollup == SidebarModel.Rollup(count: 3, needYou: 2, worst: .needsApproval))
        #expect(rollup?.label == "3 · 2 need you")
    }

    @Test func aParentWithoutChildrenHasNoRollup() {
        #expect(Self.alphaSection([Self.session("p")]).rows[0].children == nil)
    }

    @Test func doneChildrenAddNoNeedYou() {
        let section = Self.alphaSection([
            Self.session("p", created: 1), Self.session("c", parent: "p", created: 2, outcome: .done),
        ])
        #expect(section.rows[0].children == SidebarModel.Rollup(count: 1, needYou: 0, worst: nil))
        #expect(section.rows[1].glyph == .done)
    }

    @Test func aFailedOutcomeChildIsFailedInTheRollup() {
        let section = Self.alphaSection([
            Self.session("p", created: 1), Self.session("c", parent: "p", created: 2, outcome: .failed),
        ])
        #expect(section.rows[0].children?.worst == .failed)
    }

    @Test func aCollapsedParentHidesItsChildrenFromTheVisibleRows() {
        let sessions = [
            Self.session("p", created: 1), Self.session("c", parent: "p", created: 2), Self.session("x", created: 3),
        ]
        let section = Self.alphaSection(sessions, collapsedParents: [Self.id("p")])
        #expect(section.rows.map(\.name) == ["p", "c", "x"])
        #expect(section.visibleRows.map(\.name) == ["p", "x"])
        #expect(section.rows[0].childrenCollapsed)
        #expect(Self.alphaSection(sessions).visibleRows.map(\.name) == ["p", "c", "x"])
    }

    @Test func collapsedChildrenAreSkippedByQuickSwitch() {
        let model = Self.model(
            [Self.session("p", created: 1), Self.session("c", parent: "p", created: 2), Self.session("x", created: 3)],
            collapsedParents: [Self.id("p")]
        )
        #expect(model.quickSwitch.map(\.name) == ["p", "x"])
    }

    @Test func collapsingAParentEntersTheModelsEquality() {
        let sessions = [Self.session("p", created: 1), Self.session("c", parent: "p", created: 2)]
        #expect(Self.model(sessions) != Self.model(sessions, collapsedParents: [Self.id("p")]))
    }

    @Test func collapsingAParentWithoutChildrenChangesNothingVisible() {
        let section = Self.alphaSection([Self.session("p")], collapsedParents: [Self.id("p")])
        #expect(!section.rows[0].childrenCollapsed)
    }

    @Test func treeFlagsOfVisibleRowsSkipHiddenChildren() {
        let sessions = [Self.session("p", created: 1), Self.session("c", parent: "p", created: 2), Self.session("x", created: 3)]
        let section = Self.alphaSection(sessions, collapsedParents: [Self.id("p")])
        #expect(section.visibleRows.map { section.hasSiblingBelow($0) } == [true, false])
    }

    // MARK: Plan

    @Test func theParentRowCarriesItsPlanAndTheChildDoesNot() {
        let plan = SpawnPlan(id: "p", summary: "s", items: [SpawnPlanItem(id: "i", title: "t", purpose: "")], requestedAt: .distantPast)
        let section = Self.alphaSection([Self.session("p", plan: plan), Self.session("c", parent: "p", created: 1)])
        #expect(section.rows[0].plan == plan)
        #expect(section.rows[1].plan == nil)
    }

    // MARK: Detach

    private static func run() -> SidebarModel.ProjectSection {
        alphaSection([
            Self.session("p", created: 1), Self.session("c1", parent: "p", created: 2), Self.session("c2", parent: "p", created: 3),
            Self.session("x", created: 4), Self.session("y", created: 5),
        ])
    }

    @Test func droppingNextToASiblingInsideTheRunOnlyReorders() {
        let section = Self.run()
        #expect(!section.dropDetaches(child: Self.id("c1"), at: .before(Self.id("c2"))))
        #expect(!section.dropDetaches(child: Self.id("c2"), at: .before(Self.id("c1"))))
        #expect(!section.dropDetaches(child: Self.id("c1"), at: .after(Self.id("c2"))))
    }

    @Test func droppingRightBelowTheParentStaysInsideTheRun() {
        #expect(!Self.run().dropDetaches(child: Self.id("c2"), at: .after(Self.id("p"))))
    }

    @Test func droppingOnTheChildItselfStaysInsideTheRun() {
        #expect(!Self.run().dropDetaches(child: Self.id("c1"), at: .before(Self.id("c1"))))
    }

    @Test func droppingAboveTheParentOrAmongOtherRowsDetaches() {
        let section = Self.run()
        #expect(section.dropDetaches(child: Self.id("c1"), at: .before(Self.id("p"))))
        #expect(section.dropDetaches(child: Self.id("c1"), at: .before(Self.id("x"))))
        #expect(section.dropDetaches(child: Self.id("c1"), at: .after(Self.id("y"))))
        #expect(section.dropDetaches(child: Self.id("c1"), at: .after(Self.id("x"))))
    }

    @Test func droppingAtTheEndOfTheSectionDetaches() {
        #expect(Self.run().dropDetaches(child: Self.id("c1"), at: .end))
    }

    @Test func aTopLevelRowOrUnknownRowNeverDetaches() {
        let section = Self.run()
        #expect(!section.dropDetaches(child: Self.id("x"), at: .before(Self.id("y"))))
        #expect(!section.dropDetaches(child: Self.id("nobody"), at: .end))
    }

    @Test func aMenuDetachLandsRightAfterTheParentsRun() {
        let section = Self.run()
        #expect(section.detachDestination(of: Self.id("c1")) == Self.id("x"))
    }

    @Test func aMenuDetachFromTheLastRunLandsAtTheEnd() {
        let section = Self.alphaSection([Self.session("p", created: 1), Self.session("c", parent: "p", created: 2)])
        #expect(section.detachDestination(of: Self.id("c")) == nil)
    }

    @Test func detachOpsMoveTheChildBeforeTheDestination() {
        let layout = SidebarLayout(
            entries: [], sessionOrder: [Self.alpha.id: [Self.id("p"), Self.id("x"), Self.id("c1"), Self.id("y")]]
        )
        let ops = SidebarReorder.ops(moveSession: Self.id("c1"), in: Self.alpha.id, before: Self.id("x"), layout: layout)
        #expect(ops == [.moveSession(Self.alpha.id, Self.id("c1"), index: 1)])
    }

    // MARK: Search

    @Test func searchingKeepsAChildWithItsParentsRunRecomputed() {
        let model = Self.model([Self.session("p", created: 1), Self.session("needle", parent: "p", created: 2), Self.session("x", created: 3)])
        guard case .project(let section)? = model.items(matching: "needle", branch: { _ in nil }).first else {
            Issue.record("no section")
            return
        }
        #expect(section.rows.map(\.name) == ["needle"])
    }
}

@Suite(.timeLimit(.minutes(1))) struct ClientSceneStateParentCollapseTests {
    private let host = HostID(rawValue: "h")
    private func id(_ name: String) -> SessionID { SessionID(host: host, local: name) }

    @Test func collapseIsPerClientAndToggles() {
        var state = ClientSceneState()
        #expect(!state.isCollapsed(parent: id("a")))
        state.setParent(id("a"), collapsed: true)
        #expect(state.isCollapsed(parent: id("a")))
        #expect(state.collapsedParentIDs == [id("a")])
        state.setParent(id("a"), collapsed: false)
        #expect(state.collapsedParentIDs.isEmpty)
    }

    @Test func aGoneParentsKeyIsDropped() {
        var state = ClientSceneState()
        state.setParent(id("a"), collapsed: true)
        state.setParent(id("b"), collapsed: true)
        #expect(state.reconciled(withParents: [id("b")]).collapsedParentIDs == [id("b")])
    }

    @Test func collapsedParentsSurviveEncodingAndAnOlderStateDecodesWithNone() throws {
        var state = ClientSceneState()
        state.setParent(id("a"), collapsed: true)
        let decoded = try JSONDecoder().decode(ClientSceneState.self, from: JSONEncoder().encode(state))
        #expect(decoded.collapsedParentIDs == [id("a")])
        let older = try JSONDecoder().decode(ClientSceneState.self, from: Data("{}".utf8))
        #expect(older.collapsedParentIDs.isEmpty)
    }

    @Test func aMalformedKeyIsIgnored() throws {
        let state = try JSONDecoder().decode(ClientSceneState.self, from: Data(#"{"collapsedParentKeys":["h\n"]}"#.utf8))
        #expect(state.collapsedParentIDs.isEmpty)
    }

    @Test func aRemovedHostTakesItsKeysAlong() {
        var state = ClientSceneState()
        state.selectedHost = HostRef.remote("h-0a1b2c3d")
        state.setParent(id("a"), collapsed: true)
        #expect(state.collapsedParentIDs == [id("a")])
        let result = state.reconciled(withHosts: [])
        #expect(result.collapsedParentKeys.isEmpty)
    }
}
