import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct SidebarModelTests {
    static let alpha = Fixtures.project("alpha")
    static let beta = Fixtures.project("beta")

    static func worktree(_ name: String, in project: Project, path: String, status: SessionStatus = .idle, activity: TimeInterval = 0) -> Session {
        Fixtures.session(name, in: project, status: status, activity: activity, workspace: .worktree(path: path, branch: "b-\(name)", baseRef: nil, owned: true))
    }

    @Test func sessionsFollowCreationOrderByDefaultNotKindOrActivity() {
        let old = Self.worktree("old", in: Self.alpha, path: "/w/old", activity: 5)
        let root = Fixtures.session("root", in: Self.alpha, created: 2, activity: 1)
        let recent = Self.worktree("recent", in: Self.alpha, path: "/w/recent", activity: 9)
        let late = Fixtures.session("late", in: Self.alpha, created: 3, activity: 100)
        let model = SidebarModel(projects: [Self.alpha], sessions: [late, root, recent, old])
        // `old` and `recent` share created 0: id breaks the tie.
        #expect(model.sections.first?.rows.map(\.name) == ["old", "recent", "root", "late"])
    }

    @Test func theLayoutsManualSessionOrderWinsAndMissingSessionsAppendByCreation() {
        let a = Fixtures.session("a", in: Self.alpha, created: 1)
        let b = Fixtures.session("b", in: Self.alpha, created: 2)
        let c = Fixtures.session("c", in: Self.alpha, created: 3)
        let layout = SidebarLayout(sessionOrder: [Self.alpha.id: [c.id, a.id]])
        let model = SidebarModel(projects: [Self.alpha], sessions: [a, b, c], layout: layout)
        #expect(model.sections[0].rows.map(\.name) == ["c", "a", "b"])
        #expect(model.quickSwitch.map(\.name) == ["c", "a", "b"])
    }

    @Test func recentActivityOrdersSessionsByActivityThenID() {
        let a = Fixtures.session("a", in: Self.alpha, created: 1, activity: 5)
        let b = Fixtures.session("b", in: Self.alpha, created: 2, activity: 9)
        let c = Fixtures.session("c", in: Self.alpha, created: 3, activity: 5)
        let layout = SidebarLayout(sessionOrder: [Self.alpha.id: [c.id, a.id, b.id]], sessionSort: .recentActivity)
        let model = SidebarModel(projects: [Self.alpha], sessions: [a, b, c], layout: layout)
        #expect(model.sections[0].rows.map(\.name) == ["b", "a", "c"])
    }

    @Test func aBareActivityChangeTakesPartInEqualityOnlyUnderRecentActivity() {
        let a = Fixtures.session("a", in: Self.alpha, created: 1, activity: 5)
        var later = a
        later.lastActivityAt = Date(timeIntervalSince1970: 50)
        #expect(SidebarModel(projects: [Self.alpha], sessions: [a]) == SidebarModel(projects: [Self.alpha], sessions: [later]))
        let byActivity = SidebarLayout(sessionSort: .recentActivity)
        #expect(
            SidebarModel(projects: [Self.alpha], sessions: [a], layout: byActivity)
                != SidebarModel(projects: [Self.alpha], sessions: [later], layout: byActivity)
        )
    }

    @Test func statusesMapToBadges() {
        let expectations: [(SessionStatus, SidebarModel.Badge)] = [
            (.running, .running), (.creating, .running), (.waiting, .waiting), (.stopped, .stopped), (.missing, .missing), (.idle, .none), (.archived, .none),
        ]
        for (status, badge) in expectations { #expect(SidebarModel.badge(for: status) == badge) }
    }

    @Test func idleAndUnreadIsTheUnreadBadgeAndLiveStatusesWin() {
        #expect(SidebarModel.badge(for: .idle, unread: true) == .unread)
        #expect(SidebarModel.badge(for: .idle, unread: false) == SidebarModel.Badge.none)
        #expect(SidebarModel.badge(for: .running, unread: true) == .running)
        #expect(SidebarModel.badge(for: .waiting, unread: true) == .waiting)
        #expect(SidebarModel.badge(for: .stopped, unread: true) == .stopped)
        #expect(SidebarModel.badge(for: .archived, unread: true) == SidebarModel.Badge.none)
        var unread = Fixtures.session("n", in: Self.alpha)
        unread.agents[0].unread = true
        let model = SidebarModel(projects: [Self.alpha], sessions: [unread])
        #expect(model.sections[0].rows[0].badge == .unread)
    }

    @Test func anActiveLimitBadgesAnIdleSessionBelowLiveStatusesAndAboveUnread() {
        let now = Date(timeIntervalSince1970: 1_000)
        let active = AgentLimit(kind: .session, resetsAt: now.addingTimeInterval(60))
        #expect(SidebarModel.badge(for: .idle, unread: true, limit: active, now: now) == .limited)
        #expect(SidebarModel.badge(for: .idle, limit: active, now: now) == .limited)
        #expect(SidebarModel.badge(for: .running, unread: true, limit: active, now: now) == .running)
        #expect(SidebarModel.badge(for: .waiting, limit: active, now: now) == .waiting)
        #expect(SidebarModel.badge(for: .stopped, limit: active, now: now) == .stopped)
        #expect(SidebarModel.badge(for: .missing, limit: active, now: now) == .missing)
        #expect(SidebarModel.badge(for: .archived, limit: active, now: now) == SidebarModel.Badge.none)
    }

    @Test func aPastResetLimitShowsTheNormalBadgeAndAnUnknownResetIsActive() {
        let now = Date(timeIntervalSince1970: 1_000)
        let past = AgentLimit(kind: .weekly, resetsAt: now.addingTimeInterval(-1))
        #expect(SidebarModel.badge(for: .idle, unread: true, limit: past, now: now) == .unread)
        #expect(SidebarModel.badge(for: .idle, limit: past, now: now) == SidebarModel.Badge.none)
        #expect(SidebarModel.badge(for: .idle, limit: AgentLimit(kind: .other), now: now) == .limited)
    }

    @Test func aSessionRowIsLimitedWhenAnyOfItsAgentsHasAnActiveLimit() {
        let now = Date(timeIntervalSince1970: 1_000)
        var session = Fixtures.session("l", in: Self.alpha)
        var limited = session.agents[0]
        limited.id = AgentID(host: limited.id.host, local: "second")
        limited.limit = AgentLimit(kind: .session, resetsAt: now.addingTimeInterval(60))
        session.agents.append(limited)
        let model = SidebarModel(projects: [Self.alpha], sessions: [session], now: now)
        #expect(model.sections[0].rows[0].badge == .limited)
        let later = SidebarModel(projects: [Self.alpha], sessions: [session], now: now.addingTimeInterval(61))
        #expect(later.sections[0].rows[0].badge == SidebarModel.Badge.none)
    }

    static func session(_ name: String, status: SessionStatus = .idle, runningTasks: [Int?]) -> Session {
        var session = Fixtures.session(name, in: Self.alpha, status: status)
        let template = session.agents[0]
        session.agents = runningTasks.enumerated().map { offset, count in
            var agent = template
            agent.id = AgentID(host: template.id.host, local: "\(name)-\(offset)")
            agent.runningTasks = count
            return agent
        }
        return session
    }

    @Test func aRowSumsItsAgentsRunningTasks() {
        let session = Self.session("t", runningTasks: [2, nil])
        #expect(session.runningTasks == 2)
        let model = SidebarModel(projects: [Self.alpha], sessions: [session])
        #expect(model.sections[0].rows[0].runningTasks == 2)
        let none = SidebarModel(projects: [Self.alpha], sessions: [Self.session("n", runningTasks: [nil])])
        #expect(none.sections[0].rows[0].runningTasks == 0)
    }

    @Test func anArchivedSessionWithRunningTasksIsNotListed() {
        let archived = Self.session("gone", status: .archived, runningTasks: [1])
        let model = SidebarModel(projects: [Self.alpha], sessions: [archived])
        #expect(model.sections.map(\.name) == ["alpha"])
        #expect(model.sections[0].rows.isEmpty)
        #expect(model.quickSwitch.isEmpty)
    }

    @Test func theRunningCountTakesPartInEquality() {
        let one = SidebarModel(projects: [Self.alpha], sessions: [Self.session("t", runningTasks: [1])])
        let two = SidebarModel(projects: [Self.alpha], sessions: [Self.session("t", runningTasks: [2])])
        let again = SidebarModel(projects: [Self.alpha], sessions: [Self.session("t", runningTasks: [1])])
        #expect(one != two)
        #expect(one == again)
    }

    @Test func archivedSessionsNeverAppearInRows() {
        let live = Fixtures.session("live", in: Self.alpha)
        let archived = Fixtures.session("gone", in: Self.alpha, status: .archived, activity: 99)
        let model = SidebarModel(projects: [Self.alpha], sessions: [live, archived])
        #expect(model.sections.first?.rows.map(\.name) == ["live"])
        // Not even when the layout's order names it.
        let named = SidebarModel(projects: [Self.alpha], sessions: [live, archived], layout: SidebarLayout(sessionOrder: [Self.alpha.id: [archived.id, live.id]]))
        #expect(named.sections[0].rows.map(\.name) == ["live"])
    }

    @Test func aKeptArchivedSessionStaysInItsPlace() {
        let live = Fixtures.session("live", in: Self.alpha)
        let archived = Fixtures.session("gone", in: Self.alpha, status: .archived)
        let layout = SidebarLayout(sessionOrder: [Self.alpha.id: [archived.id, live.id]])
        let model = SidebarModel(projects: [Self.alpha], sessions: [live, archived], layout: layout, keeping: [archived.id])
        #expect(model.sections[0].rows.map(\.name) == ["gone", "live"])
        #expect(model.sections[0].rows[0].badge == SidebarModel.Badge.none)
    }

    @Test func anArchivedSessionDoesNotMakeALiveOneShared() {
        let live = Fixtures.session("live", in: Self.alpha)
        let archived = Fixtures.session("gone", in: Self.alpha, status: .archived)
        let model = SidebarModel(projects: [Self.alpha], sessions: [live, archived])
        #expect(model.sections[0].rows[0].sharedWorkspace == false)
    }

    @Test func sessionsSharingAWorkspaceAreMarked() {
        let one = Fixtures.session("one", in: Self.alpha)
        let two = Fixtures.session("two", in: Self.alpha)
        let alone = Self.worktree("alone", in: Self.alpha, path: "/w/alone")
        let model = SidebarModel(projects: [Self.alpha], sessions: [one, two, alone])
        let byName = Dictionary(uniqueKeysWithValues: model.sections[0].rows.map { ($0.name, $0.sharedWorkspace) })
        #expect(byName == ["one": true, "two": true, "alone": false])
    }

    @Test func quickSwitchOrderFollowsTheSidebarNotRecency() {
        let root = Fixtures.session("root", in: Self.alpha, activity: 1)
        let worktree = Self.worktree("wt", in: Self.alpha, path: "/w/wt", activity: 9)
        let archived = Fixtures.session("old", in: Self.alpha, status: .archived, activity: 50)
        let other = Fixtures.session("other", in: Self.beta, activity: 100)
        let model = SidebarModel(projects: [Self.alpha, Self.beta], sessions: [other, archived, worktree, root])
        #expect(model.quickSwitchOrder == [root.id, worktree.id, other.id])
        #expect(model.quickSwitchOrder == model.sections.flatMap(\.rows).map(\.id))
    }

    @Test func equalActivityFallsBackToTheIDWhateverTheInputOrder() {
        let a = Fixtures.session("a", in: Self.alpha, activity: 5)
        let b = Fixtures.session("b", in: Self.alpha, activity: 5)
        let c = Fixtures.session("c", in: Self.alpha, activity: 5)
        for input in [[a, b, c], [c, b, a], [b, c, a]] {
            let model = SidebarModel(projects: [Self.alpha], sessions: input)
            #expect(model.sections[0].rows.map(\.name) == ["a", "b", "c"])
            #expect(model.quickSwitchOrder == [a.id, b.id, c.id])
        }
    }

    @Test func countsAndQuickSwitchOrderSpanProjectsAndSkipArchived() {
        let sessions = (0 ..< 11).map { Fixtures.session("s\($0)", in: $0.isMultiple(of: 2) ? Self.alpha : Self.beta, status: $0 == 3 ? .waiting : ($0 == 4 ? .running : .idle), activity: TimeInterval($0)) }
            + [Fixtures.session("old", in: Self.alpha, status: .archived, activity: 100)]
        let model = SidebarModel(projects: [Self.alpha, Self.beta], sessions: sessions)
        #expect(model.waitingCount == 1)
        #expect(model.runningCount == 1)
        #expect(model.quickSwitchOrder.count == 9)
        #expect(model.quickSwitchOrder.first == sessions[0].id)
        #expect(!model.quickSwitchOrder.contains(sessions[11].id))
    }

    @Test func quickSwitchItemsCarryTheNamesInSidebarOrder() {
        let b = Fixtures.session("beta-one", in: Self.beta, activity: 100)
        let a = Fixtures.session("alpha-one", in: Self.alpha, activity: 1)
        let old = Fixtures.session("old", in: Self.alpha, status: .archived, activity: 50)
        let model = SidebarModel(projects: [Self.alpha, Self.beta], sessions: [b, old, a])
        #expect(model.quickSwitch.map(\.name) == ["alpha-one", "beta-one"])
        #expect(model.quickSwitch.map(\.id) == model.quickSwitchOrder)
    }

    // MARK: Groups (#304)

    static let gamma = Fixtures.project("gamma")
    static let delta = Fixtures.project("delta")
    static let work = GroupID(host: Fixtures.host, local: "work")
    static let empty = GroupID(host: Fixtures.host, local: "empty")

    /// alpha (top), Work [gamma, beta], Empty [], delta (top).
    static let grouped = SidebarLayout(entries: [
        .project(alpha.id),
        .group(SidebarGroup(id: work, name: "Work", projectIDs: [gamma.id, beta.id])),
        .group(SidebarGroup(id: empty, name: "Empty")),
        .project(delta.id),
    ])

    static func groupedModel(collapsed: Set<GroupID> = [], sessions: [Session]? = nil) -> SidebarModel {
        let projects = [alpha, beta, gamma, delta]
        return SidebarModel(
            projects: projects, sessions: sessions ?? projects.map { Fixtures.session("s-\($0.name)", in: $0) }, layout: grouped,
            collapsedGroups: collapsed
        )
    }

    static func describe(_ items: [SidebarModel.Item]) -> [String] {
        items.map { item in
            switch item {
            case .group(let header): "[\(header.name):\(header.projectCount)\(header.isCollapsed ? " collapsed" : "")]"
            case .project(let section): section.name
            }
        }
    }

    @Test func groupsGiveHeadersFollowedByTheirMembersAmongTopLevelProjects() {
        let model = Self.groupedModel()
        #expect(Self.describe(model.items) == ["alpha", "[Work:2]", "gamma", "beta", "[Empty:0]", "delta"])
        #expect(model.sections.map(\.name) == ["alpha", "gamma", "beta", "delta"])
        #expect(model.sections.map { $0.group?.id } == [nil, Self.work, Self.work, nil])
        #expect(model.sections.map { $0.group?.isFirstInGroup } == [nil, true, false, nil])
        #expect(model.sections[1].group == SidebarModel.GroupRef(id: Self.work, name: "Work", isFirstInGroup: true, isCollapsed: false, projectCount: 2))
        #expect(model.quickSwitch.map(\.name) == ["s-alpha", "s-gamma", "s-beta", "s-delta"])
        #expect(model.items.map(\.id) == [
            .project(Self.alpha.id), .group(Self.work), .project(Self.gamma.id), .project(Self.beta.id), .group(Self.empty), .project(Self.delta.id),
        ])
    }

    @Test func anEmptyGroupIsAHeaderOnly() {
        let model = SidebarModel(projects: [], sessions: [], layout: SidebarLayout(entries: [.group(SidebarGroup(id: Self.empty, name: "Empty"))]))
        #expect(Self.describe(model.items) == ["[Empty:0]"])
        #expect(model.sections.isEmpty)
        #expect(model.quickSwitch.isEmpty)
    }

    @Test func aGroupWhoseProjectsAreAllUnknownIsEmpty() {
        let model = SidebarModel(projects: [Self.alpha], sessions: [], layout: SidebarLayout(entries: [
            .group(SidebarGroup(id: Self.work, name: "Work", projectIDs: [Self.gamma.id])),
        ]))
        // gamma is unknown (dropped), alpha is missing from the layout (appended top-level).
        #expect(Self.describe(model.items) == ["[Work:0]", "alpha"])
    }

    @Test func aCollapsedGroupHidesItsMembersAndTheirSessionsFromQuickSwitch() {
        let model = Self.groupedModel(collapsed: [Self.work])
        #expect(Self.describe(model.items) == ["alpha", "[Work:2 collapsed]", "[Empty:0]", "delta"])
        #expect(model.sections.map(\.name) == ["alpha", "delta"])
        #expect(model.quickSwitch.map(\.name) == ["s-alpha", "s-delta"])
    }

    @Test func anUnknownCollapsedGroupChangesNothingAndCollapsingKeepsTheCounts() {
        #expect(Self.groupedModel(collapsed: [GroupID(host: Fixtures.host, local: "gone")]) == Self.groupedModel())
        let busy = [Fixtures.session("busy", in: Self.gamma, status: .running)]
        #expect(Self.groupedModel(collapsed: [Self.work], sessions: busy).runningCount == 1)
    }

    /// #1604: the merge queue's question counts like an agent's, and shows over everything but one.
    @Test func workWaitingForTheApprovalToLandNeedsThePerson() throws {
        let quiet = Fixtures.session("quiet", in: Self.beta), busy = Fixtures.session("busy", in: Self.beta, status: .running)
        var asking = Fixtures.session("asking", in: Self.beta, status: .waiting)
        asking.agents[0].pendingRequest = PendingRequestSummary(requestID: "r", kind: .question, tool: "AskUserQuestion", detail: "?")
        let missing = Fixtures.session("missing", in: Self.beta, status: .missing)
        let sessions = [quiet, busy, asking, missing]
        func model(_ held: [Session]) -> SidebarModel {
            SidebarModel(
                projects: [Self.alpha, Self.beta, Self.gamma, Self.delta], sessions: sessions, layout: Self.grouped, landingApprovals: Set(held.map(\.id)))
        }
        func rows(_ model: SidebarModel) -> [SessionID: SidebarModel.Row] {
            Dictionary(uniqueKeysWithValues: model.sections.flatMap(\.rows).map { ($0.id, $0) })
        }
        let plain = rows(model([])), held = rows(model(sessions))
        #expect(plain.values.filter(\.needsInput).map(\.id) == [asking.id])
        #expect(held.values.allSatisfy(\.needsInput) && plain[quiet.id] != held[quiet.id])
        #expect(held[quiet.id]?.glyph == .waitingApproval && held[busy.id]?.glyph == .waitingApproval)
        #expect(held[asking.id]?.glyph == .waitingQuestion && held[missing.id]?.glyph == .missing)
        let header = try #require(model([quiet, busy]).items.lazy.compactMap { if case .group(let header) = $0 { header } else { nil } }.first)
        #expect(header.attentionCount == 3)
    }

    @Test func theAttentionCountCountsPendingSessionsOfTheGroupHomesIncludedArchivedNot() {
        let pending = PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash", detail: "ls")
        func waiting(_ name: String, in project: Project, status: SessionStatus = .waiting) -> Session {
            var session = Fixtures.session(name, in: project, status: status)
            session.agents[0].pendingRequest = pending
            return session
        }
        let home = waiting("home", in: Self.gamma)
        let other = waiting("other", in: Self.beta)
        let archived = waiting("old", in: Self.beta, status: .archived)
        let outside = waiting("out", in: Self.alpha)
        let quiet = Fixtures.session("quiet", in: Self.beta)
        let gamma = Self.gamma
        let model = SidebarModel(
            projects: [Self.alpha, Self.beta, gamma, Self.delta], sessions: [home, other, archived, outside, quiet], layout: Self.grouped
        )
        let headers = model.items.compactMap { if case .group(let header) = $0 { header } else { nil } }
        #expect(headers.map(\.attentionCount) == [2, 0])
        // Computed while collapsed too (the UI shows it only then).
        let collapsed = SidebarModel(
            projects: [Self.alpha, Self.beta, gamma, Self.delta], sessions: [home, other, archived, outside, quiet], layout: Self.grouped,
            collapsedGroups: [Self.work]
        )
        #expect(collapsed.items.compactMap { if case .group(let header) = $0 { header.attentionCount } else { nil } } == [2, 0])
    }

    @Test func projectsMissingFromTheLayoutAreAppendedTopLevel() {
        let layout = SidebarLayout(entries: [.project(Self.beta.id)])
        let model = SidebarModel(projects: [Self.alpha, Self.beta], sessions: [], layout: layout)
        #expect(model.sections.map(\.name) == ["beta", "alpha"])
    }

    @Test func alphabeticalSortsTopLevelProjectsAndEachGroupsMembersKeepingGroupsInPlace() {
        let layout = SidebarLayout(
            entries: [
                .project(Self.delta.id),
                .group(SidebarGroup(id: Self.work, name: "Work", projectIDs: [Self.gamma.id, Self.beta.id])),
                .project(Self.alpha.id),
            ],
            projectSort: .alphabetical
        )
        let model = SidebarModel(projects: [Self.alpha, Self.beta, Self.gamma, Self.delta], sessions: [], layout: layout)
        #expect(Self.describe(model.items) == ["alpha", "[Work:2]", "beta", "gamma", "delta"])
    }

    @Test func noProjectsHaveNoSections() {
        let model = SidebarModel(projects: [], sessions: [])
        #expect(model.sections.isEmpty)
        #expect(model.items.isEmpty)
        #expect(model.quickSwitch.isEmpty)
    }
}

// MARK: - No project home (#893)

extension SidebarModelTests {
    /// A session named after its project (a former home) is an ordinary row, in the session order like any other.
    @Test func aFormerHomeIsAnOrdinaryRow() {
        let former = Fixtures.session("alpha", in: Self.alpha, created: 1)
        let other = Fixtures.session("other", in: Self.alpha, created: 2)
        let model = SidebarModel(projects: [Self.alpha], sessions: [other, former])
        #expect(model.sections[0].rows.map(\.id) == [former.id, other.id])
        #expect(model.quickSwitchOrder == [former.id, other.id])
        let reordered = SidebarModel(
            projects: [Self.alpha], sessions: [other, former], layout: SidebarLayout(sessionOrder: [Self.alpha.id: [other.id, former.id]])
        )
        #expect(reordered.sections[0].rows.map(\.id) == [other.id, former.id])
    }

    /// A project with no live session is a header alone: listed, no rows, nothing in quick switch.
    @Test func aProjectWithoutSessionsIsAHeaderAlone() {
        let archived = Fixtures.session("gone", in: Self.alpha, status: .archived)
        let model = SidebarModel(projects: [Self.alpha, Self.beta], sessions: [archived])
        #expect(model.sections.map(\.name) == ["alpha", "beta"])
        #expect(model.sections.allSatisfy { $0.rows.isEmpty })
        #expect(model.quickSwitch.isEmpty)
    }

    @Test func theAttentionRowsKeepOnlyTheBadgeAndNameTheSession() {
        let former = Fixtures.session("alpha", in: Self.alpha, status: .running, activity: 1)
        let running = Fixtures.session("busy", in: Self.alpha, status: .running, activity: 9)
        let idle = Fixtures.session("idle", in: Self.alpha, activity: 5)
        let model = SidebarModel(projects: [Self.alpha], sessions: [running, idle, former])
        let section = model.sections[0]
        let rows = section.rows(with: .running)
        #expect(Set(rows.map(\.name)) == ["alpha", "busy"])
        #expect(section.rows(with: .waiting).isEmpty)
        #expect(Set(rows.map(section.attentionLabel(for:))) == ["alpha · alpha", "alpha · busy"])
        #expect(rows.map(section.attentionParts(for:)).allSatisfy { $0.project == "alpha" })
    }
}
