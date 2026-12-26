import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #704: the hierarchy's row wording, trailing items and child geometry.
@Suite(.timeLimit(.minutes(1))) struct SidebarHierarchyRowTests {
    private static let now = Date(timeIntervalSince1970: 1_000)
    private static let rollup = SidebarModel.Rollup(count: 3, needYou: 1, worst: .needsApproval)

    private static let host = HostID(rawValue: "mac")
    private static let project = Project(id: ProjectID(host: host, local: "p"), name: "demo", path: "/demo", isGitRepository: true)

    private static func session(_ name: String) -> Session {
        let agent = Agent(id: AgentID(host: host, local: "a-\(name)"), conversationID: "c-\(name)", previousConversationIDs: [])
        return Session(
            id: SessionID(host: host, local: "s-\(name)"), projectID: project.id, name: name, workspace: .root,
            status: .idle, agents: [agent], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    private static func parent(
        _ name: String, project: String? = nil, glyph: SidebarModel.GlyphState = .idle, outcome: SessionOutcome? = nil
    ) -> SidebarModel.CrossProjectParent {
        .init(id: SessionID(host: host, local: "s-\(name)"), name: name, projectName: project, glyph: glyph, outcome: outcome)
    }

    // MARK: Wording

    @Test func aCollapsedParentsTooltipAndLabelCarryTheFullRollup() {
        let content = SidebarRowContent(name: "epic", glyph: .idle, childrenRollup: Self.rollup, childrenCollapsed: true)
        #expect(SidebarRowText.help(content, now: Self.now)?.contains("Children: 3 · 1 needs you") == true)
        #expect(SidebarRowText.accessibilityLabel(content, provider: nil, now: Self.now).contains("Children: 3 · 1 needs you"))
    }

    @Test func anExpandedParentSaysNothingAboutItsChildren() {
        let content = SidebarRowContent(name: "epic", glyph: .idle, childrenRollup: Self.rollup, childrenCollapsed: false)
        #expect(SidebarRowText.help(content, now: Self.now) == nil)
        #expect(!SidebarRowText.accessibilityLabel(content, provider: nil, now: Self.now).contains("Children"))
    }

    @Test func aCrossProjectChildNamesItsParent() {
        let content = SidebarRowContent(name: "fix", glyph: .idle, crossProjectParent: Self.parent("epic"))
        #expect(SidebarRowText.help(content, now: Self.now) == "From epic")
        #expect(SidebarRowText.accessibilityLabel(content, provider: nil, now: Self.now) == "fix, from epic")
    }

    @Test func theParentMarkersTooltipDescribesTheParent() {
        #expect(SidebarRowText.parentAction(Self.parent("epic")) == "Go to “epic”")
        #expect(SidebarRowText.parentHelp(Self.parent("epic", project: "alpha", glyph: .working))
            == "Go to “epic”\nIt started this session\nProject: alpha\nWorking")
        let outcome = SessionOutcome(state: .failed, summary: "build broke", at: .distantPast)
        #expect(SidebarRowText.parentHelp(Self.parent("epic", glyph: .failed, outcome: outcome))
            == "Go to “epic”\nIt started this session\nFailed\nbuild broke")
        #expect(SidebarRowText.parentHelp(Self.parent("epic")).hasSuffix("Idle"))
    }

    @Test func aParentsTooltipHasItsPlanLine() {
        let plan = SpawnPlan(id: "p", summary: "", items: [SpawnPlanItem(id: "i", title: "t", purpose: "")], state: .approved, requestedAt: .distantPast)
        let content = SidebarRowContent(name: "epic", glyph: .idle, plan: plan)
        #expect(SidebarRowText.help(content, now: Self.now) == "Plan: 1 of 1 session left")
        #expect(!SidebarRowText.accessibilityLabel(content, provider: nil, now: Self.now).contains("Plan"))
    }

    @Test func theOutcomeGlyphsKeepTheirWordsAndSummary() {
        let content = SidebarRowContent(name: "c", glyph: .failed, outcomeSummary: "build broke")
        #expect(SidebarRowText.help(content, now: Self.now)?.contains("build broke") == true)
    }

    /// #1366: an outcome the daemon inferred says so; the agent's own report reads as its summary alone.
    @Test func anInferredOutcomeIsWordedAsInferred() {
        let reported = SessionOutcome(state: .done, summary: "merged", at: .distantPast)
        let inferred = SessionOutcome(state: .done, summary: "landed", at: .distantPast, inferred: true)
        #expect(SidebarRowText.outcomeWords(reported) == "merged")
        #expect(SidebarRowText.outcomeWords(inferred) == "landed (inferred: the agent didn't report)")
        var session = Self.session("c")
        session.agents[0].outcome = inferred
        let model = SidebarModel(projects: [Self.project], sessions: [session])
        let content = SidebarRowContent(row: model.sections[0].rows[0])
        #expect(content.outcomeSummary == "landed (inferred: the agent didn't report)")
    }

    @Test func contentFromARowCarriesTheHierarchyFields() {
        var parent = Self.session("p")
        parent.plan = SpawnPlan(id: "p", summary: "", items: [], requestedAt: .distantPast)
        var child = Self.session("c")
        child.parentID = parent.id
        let model = SidebarModel(projects: [Self.project], sessions: [parent, child], collapsedParents: [parent.id])
        let rows = model.sections[0].rows
        let parentContent = SidebarRowContent(row: rows[0])
        #expect(parentContent.childrenCollapsed)
        #expect(parentContent.childrenRollup?.count == 1)
        #expect(parentContent.plan == parent.plan)
        #expect(parentContent.hasChildren)
        #expect(!SidebarRowContent(row: rows[1]).hasChildren)
    }

    // MARK: Trailing items

    @Test func aParentShowsItsToggleAndACollapsedOneItsRollupToo() {
        let open = SidebarRowContent(name: "p", glyph: .idle, childrenRollup: Self.rollup, childrenCollapsed: false)
        #expect(SidebarRowStyle.trailingItems(open) == [.childrenToggle])
        let closed = SidebarRowContent(name: "p", glyph: .idle, childrenRollup: Self.rollup, childrenCollapsed: true)
        #expect(SidebarRowStyle.trailingItems(closed) == [.childrenRollup, .childrenToggle])
    }

    @Test func aCrossProjectChildShowsTheMarkerAlone() {
        let content = SidebarRowContent(name: "c", glyph: .working, runningTasks: 1, crossProjectParent: Self.parent("p"))
        #expect(SidebarRowStyle.trailingItems(content) == [.parentMarker])
    }

    @Test func aPlainRowHasNoHierarchyItems() {
        #expect(SidebarRowStyle.trailingItems(SidebarRowContent(name: "a", glyph: .idle)).isEmpty)
    }

    // MARK: Geometry

    @Test func aChildStepsInByTheChildIndent() {
        let parent = SidebarMetrics.sessionTextInset(projectLeading: 0)
        #expect(SidebarMetrics.childTextInset(projectLeading: 0) == parent + 22)
        #expect(SidebarMetrics.childIndent == 22)
    }

    @Test func theChildTrunkRunsDownFromTheParentsGlyphCentre() {
        let parentInset = SidebarMetrics.sessionTextInset(projectLeading: 0)
        #expect(SidebarMetrics.childTrunkX(projectLeading: 0) == SidebarMetrics.gutterCentre(textInset: parentInset))
    }

    @Test func aChildsElbowEndsShortOfItsGlyph() {
        let childInset = SidebarMetrics.childTextInset(projectLeading: 0)
        let glyphLeft = SidebarMetrics.gutterCentre(textInset: childInset) - SidebarMetrics.glyph / 2
        #expect(SidebarMetrics.childElbowEnd(projectLeading: 0) == glyphLeft - SidebarMetrics.treeElbowGap)
        #expect(SidebarMetrics.childElbowEnd(projectLeading: 0) > SidebarMetrics.childTrunkX(projectLeading: 0))
    }

    @Test func theChildElbowShapeDrawsTheOuterTrunkOnlyWhileItContinues() {
        let through = SidebarTreeElbow(
            projectLeading: 0, isLast: false, elbowY: 16, nesting: .child(trunkContinues: true)
        ).path(in: CGRect(x: 0, y: 0, width: 200, height: 32))
        let ends = SidebarTreeElbow(
            projectLeading: 0, isLast: false, elbowY: 16, nesting: .child(trunkContinues: false)
        ).path(in: CGRect(x: 0, y: 0, width: 200, height: 32))
        let trunkX = SidebarMetrics.trunkX(projectLeading: 0)
        #expect(through.strokedPath(StrokeStyle(lineWidth: 2)).contains(CGPoint(x: trunkX, y: 30)))
        #expect(!ends.strokedPath(StrokeStyle(lineWidth: 2)).contains(CGPoint(x: trunkX, y: 30)))
    }

    @Test func aParentWithVisibleChildrenDrawsALineBelowItsGlyph() {
        let line = SidebarTreeElbow(
            projectLeading: 0, isLast: true, elbowY: SidebarMetrics.sessionElbowY, nesting: .parent
        ).path(in: CGRect(x: 0, y: 0, width: 200, height: 32))
        let x = SidebarMetrics.childTrunkX(projectLeading: 0)
        let glyphBottom = SidebarMetrics.sessionElbowY + SidebarMetrics.glyph / 2
        let stroked = line.strokedPath(StrokeStyle(lineWidth: 2))
        // Clear of the glyph by the elbow gap, like an elbow's end.
        #expect(!stroked.contains(CGPoint(x: x, y: glyphBottom + 1)))
        #expect(stroked.contains(CGPoint(x: x, y: glyphBottom + SidebarMetrics.treeElbowGap + 2)))
        #expect(line.strokedPath(StrokeStyle(lineWidth: 2)).contains(CGPoint(x: x, y: 31)))
    }

    // MARK: Nesting

    @Test func nestingFollowsTheRowsPlaceInItsSection() {
        func session(_ name: String, parent: String? = nil, created: TimeInterval) -> Session {
            var session = Self.session(name)
            session.createdAt = Date(timeIntervalSince1970: created)
            session.parentID = parent.map { SessionID(host: Self.host, local: "s-\($0)") }
            return session
        }
        let sessions = [session("p", created: 1), session("c", parent: "p", created: 2), session("x", created: 3)]
        func nestings(collapsed: Set<SessionID> = []) -> [SidebarTreeNesting] {
            let section = SidebarModel(projects: [Self.project], sessions: sessions, collapsedParents: collapsed).sections[0]
            return section.rows.map { SidebarTreeNesting(row: $0, in: section) }
        }
        #expect(nestings() == [.parent, .child(trunkContinues: true), .top])
        // Collapsed: no line to children that aren't listed.
        #expect(nestings(collapsed: [SessionID(host: Self.host, local: "s-p")]) == [.top, .child(trunkContinues: true), .top])
    }

    @Test func aChildOfTheLastParentLetsTheTrunkEnd() {
        var child = Self.session("c")
        child.parentID = SessionID(host: Self.host, local: "s-p")
        child.createdAt = Date(timeIntervalSince1970: 2)
        let section = SidebarModel(projects: [Self.project], sessions: [Self.session("p"), child]).sections[0]
        #expect(SidebarTreeNesting(row: section.rows[1], in: section) == .child(trunkContinues: false))
    }
}
