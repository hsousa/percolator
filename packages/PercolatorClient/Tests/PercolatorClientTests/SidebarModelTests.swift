import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite struct SidebarModelTests {
    static let alpha = Fixtures.project("alpha")
    static let beta = Fixtures.project("beta")

    static func worktree(_ name: String, in project: Project, path: String, status: SessionStatus = .idle, activity: TimeInterval = 0) -> Session {
        Fixtures.session(name, in: project, status: status, activity: activity, workspace: .worktree(path: path, branch: "b-\(name)", baseRef: nil, owned: true))
    }

    @Test func rootSessionsSortFirstThenByLastActivity() {
        let root = Fixtures.session("root", in: Self.alpha, activity: 1)
        let old = Self.worktree("old", in: Self.alpha, path: "/w/old", activity: 5)
        let recent = Self.worktree("recent", in: Self.alpha, path: "/w/recent", activity: 9)
        let model = SidebarModel(projects: [Self.alpha], sessions: [old, recent, root])
        #expect(model.sections.first?.rows.map(\.name) == ["root", "recent", "old"])
        #expect(model.sections.first?.rows.map(\.kind) == [.root, .worktree, .worktree])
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
        unread.unread = true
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
        // Not even when the filter names it.
        let filtered = SidebarModel(projects: [Self.alpha, Self.beta], sessions: [live, archived], filter: "gone")
        #expect(filtered.sections.isEmpty)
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

    @Test func aFilterMatchesSessionAndProjectNamesAndHidesEmptySections() {
        let a = Fixtures.session("login fix", in: Self.alpha)
        let b = Fixtures.session("other", in: Self.beta)
        #expect(SidebarModel(projects: [Self.alpha, Self.beta], sessions: [a, b], filter: "LOGIN").sections.map(\.name) == ["alpha"])
        #expect(SidebarModel(projects: [Self.alpha, Self.beta], sessions: [a, b], filter: "beta").sections.map(\.name) == ["beta"])
        #expect(SidebarModel(projects: [Self.alpha, Self.beta], sessions: [a, b], filter: "zzz").sections.isEmpty)
        #expect(SidebarModel(projects: [Self.alpha, Self.beta], sessions: [a], filter: "").sections.map(\.name) == ["alpha", "beta"])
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

    @Test func tiesBreakWithinEachGroupAndGroupsKeepTheirPrecedence() {
        let wtB = Self.worktree("wt-b", in: Self.alpha, path: "/w/b", activity: 9)
        let wtA = Self.worktree("wt-a", in: Self.alpha, path: "/w/a", activity: 9)
        let rootB = Fixtures.session("root-b", in: Self.alpha, activity: 1)
        let rootA = Fixtures.session("root-a", in: Self.alpha, activity: 1)
        let model = SidebarModel(projects: [Self.alpha], sessions: [wtB, rootB, wtA, rootA])
        #expect(model.sections[0].rows.map(\.name) == ["root-a", "root-b", "wt-a", "wt-b"])
        #expect(model.quickSwitchOrder == [rootA.id, rootB.id, wtA.id, wtB.id])
    }

    @Test func quickSwitchOrderRespectsTheFilter() {
        let login = Fixtures.session("login", in: Self.alpha, activity: 1)
        let other = Fixtures.session("other", in: Self.beta, activity: 100)
        let model = SidebarModel(projects: [Self.alpha, Self.beta], sessions: [login, other], filter: "login")
        #expect(model.quickSwitchOrder == [login.id])
    }

    @Test func countsAndQuickSwitchOrderSpanProjectsAndSkipArchived() {
        let sessions = (0 ..< 11).map { Fixtures.session("s\($0)", in: $0.isMultiple(of: 2) ? Self.alpha : Self.beta, status: $0 == 3 ? .waiting : ($0 == 4 ? .running : .idle), activity: TimeInterval($0)) }
            + [Fixtures.session("old", in: Self.alpha, status: .archived, activity: 100)]
        let model = SidebarModel(projects: [Self.alpha, Self.beta], sessions: sessions)
        #expect(model.waitingCount == 1)
        #expect(model.runningCount == 1)
        #expect(model.quickSwitchOrder.count == 9)
        #expect(model.quickSwitchOrder.first == sessions[10].id)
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

    // MARK: Group headers

    static func project(_ name: String, at path: String) -> Project {
        Project(id: ProjectID(host: Fixtures.host, local: "p-\(name)"), name: name, path: path, isGitRepository: true)
    }

    static func headers(_ projects: [Project], filter: String = "", groupByParent: Bool = true, home: String = "/Users/h") -> [String?] {
        let sessions = projects.map { Fixtures.session("s-\($0.name)", in: $0) }
        return SidebarModel(projects: projects, sessions: sessions, filter: filter, groupByParent: groupByParent, home: home)
            .sections.map(\.groupHeader)
    }

    @Test func theFirstSectionOfEachRunGetsTheHeader() {
        let projects = [
            Self.project("a", at: "/Users/h/Code/a"), Self.project("b", at: "/Users/h/Code/b"),
            Self.project("c", at: "/Users/h/Play/c"),
        ]
        #expect(Self.headers(projects) == ["~/Code", nil, "~/Play"])
    }

    @Test func theRawParentPathAccompaniesEachHeader() {
        let projects = [
            Self.project("a", at: "/Users/h/a"), Self.project("b", at: "/Users/h/Code/b"),
            Self.project("c", at: "/Users/h/Code/c"), Self.project("d", at: "/opt/d"),
        ]
        let sessions = projects.map { Fixtures.session("s-\($0.name)", in: $0) }
        let grouped = SidebarModel(projects: projects, sessions: sessions, groupByParent: true, home: "/Users/h")
        #expect(grouped.sections.map(\.groupHeader) == ["~", "~/Code", nil, "/opt"])
        #expect(grouped.sections.map(\.groupParentPath) == ["/Users/h", "/Users/h/Code", nil, "/opt"])
        let flat = SidebarModel(projects: projects, sessions: sessions, groupByParent: false, home: "/Users/h")
        #expect(flat.sections.allSatisfy { $0.groupParentPath == nil })
    }

    @Test func nonAdjacentProjectsWithTheSameParentEachGetAHeader() {
        let projects = [
            Self.project("a", at: "/Users/h/Code/a"), Self.project("m", at: "/Users/h/Play/m"),
            Self.project("b", at: "/Users/h/Code/b"),
        ]
        #expect(Self.headers(projects) == ["~/Code", "~/Play", "~/Code"])
    }

    @Test func aDifferentlyParentedProjectInTheMiddleSplitsARun() {
        let projects = [
            Self.project("a", at: "/Users/h/Code/a"), Self.project("b", at: "/Users/h/Code/b"),
            Self.project("m", at: "/Users/h/Play/m"),
            Self.project("c", at: "/Users/h/Code/c"), Self.project("d", at: "/Users/h/Code/d"),
        ]
        #expect(Self.headers(projects) == ["~/Code", nil, "~/Play", "~/Code", nil])
    }

    @Test func aFilterThatHidesAWholeGroupDropsItsHeader() {
        let projects = [Self.project("a", at: "/Users/h/Code/a"), Self.project("m", at: "/Users/h/Play/m")]
        #expect(Self.headers(projects, filter: "m") == ["~/Play"])
    }

    @Test func aFilterKeepingOneProjectOfAGroupKeepsTheHeaderOnIt() {
        let projects = [
            Self.project("a", at: "/Users/h/Code/a"), Self.project("b", at: "/Users/h/Code/b"),
            Self.project("c", at: "/Users/h/Code/c"),
        ]
        #expect(Self.headers(projects, filter: "b") == ["~/Code"])
    }

    @Test func aFilterRemovingTheFirstOfARunMovesTheHeaderToTheNextSurvivor() {
        let projects = [Self.project("a", at: "/Users/h/Code/a"), Self.project("b", at: "/Users/h/Code/b")]
        #expect(Self.headers(projects, filter: "b") == ["~/Code"])
    }

    @Test func withoutTheFlagNoSectionHasAHeader() {
        let projects = [Self.project("a", at: "/Users/h/Code/a"), Self.project("m", at: "/Users/h/Play/m")]
        #expect(Self.headers(projects, groupByParent: false) == [nil, nil])
    }

    @Test func theHomeDirectoryIsAbbreviatedToTilde() {
        let projects = [
            Self.project("a", at: "/Users/h/a"), Self.project("b", at: "/Users/h/Code/deep/b"),
            Self.project("c", at: "/Users/hx/c"),
        ]
        #expect(Self.headers(projects) == ["~", "~/Code/deep", "/Users/hx"])
    }

    @Test func aPathOutsideHomeStaysAbsolute() {
        let projects = [Self.project("a", at: "/opt/work/a"), Self.project("r", at: "/r")]
        #expect(Self.headers(projects) == ["/opt/work", "/"])
    }

    @Test func aTrailingSlashOnHomeIsIgnored() {
        #expect(Self.headers([Self.project("a", at: "/Users/h/Code/a")], home: "/Users/h/") == ["~/Code"])
    }

    @Test func noProjectsHaveNoSections() {
        let model = SidebarModel(projects: [], sessions: [], groupByParent: true)
        #expect(model.sections.isEmpty)
        #expect(model.quickSwitch.isEmpty)
    }

    @Test func groupingDoesNotChangeTheQuickSwitchOrder() {
        let projects = [Self.project("a", at: "/Users/h/Code/a"), Self.project("m", at: "/Users/h/Play/m"), Self.project("b", at: "/Users/h/Code/b")]
        let sessions = projects.map { Fixtures.session("s-\($0.name)", in: $0) }
        let flat = SidebarModel(projects: projects, sessions: sessions, groupByParent: false, home: "/Users/h")
        let grouped = SidebarModel(projects: projects, sessions: sessions, groupByParent: true, home: "/Users/h")
        #expect(grouped.quickSwitch == flat.quickSwitch)
        #expect(grouped.quickSwitchOrder.count == 3)
    }

    // MARK: Collapsed groups

    static let twoGroups = [
        project("a", at: "/Users/h/Code/a"), project("b", at: "/Users/h/Code/b"), project("m", at: "/Users/h/Play/m"),
    ]

    static func collapsed(_ paths: Set<String>, filter: String = "", groupByParent: Bool = true) -> SidebarModel {
        let sessions = twoGroups.map { Fixtures.session("s-\($0.name)", in: $0) }
        return SidebarModel(
            projects: twoGroups, sessions: sessions, filter: filter, groupByParent: groupByParent,
            collapsedGroups: paths, home: "/Users/h"
        )
    }

    @Test func aCollapsedGroupMarksEverySectionOfItAndKeepsTheHeader() {
        let model = Self.collapsed(["/Users/h/Code"])
        #expect(model.sections.map(\.isCollapsed) == [true, true, false])
        #expect(model.sections.map(\.groupHeader) == ["~/Code", nil, "~/Play"])
    }

    @Test func aCollapsedGroupsSessionsAreNotQuickSwitchTargets() {
        #expect(Self.collapsed(["/Users/h/Code"]).quickSwitch.map(\.name) == ["s-m"])
        #expect(Self.collapsed([]).quickSwitch.map(\.name) == ["s-a", "s-b", "s-m"])
    }

    @Test func aFilterShowsCollapsedGroupsExpanded() {
        let model = Self.collapsed(["/Users/h/Code"], filter: "b")
        #expect(model.sections.map(\.isCollapsed) == [false])
        #expect(model.quickSwitch.map(\.name) == ["s-b"])
    }

    @Test func withoutGroupingNothingIsCollapsed() {
        let model = Self.collapsed(["/Users/h/Code"], groupByParent: false)
        #expect(model.sections.allSatisfy { !$0.isCollapsed })
        #expect(model.quickSwitch.count == 3)
    }

    @Test func anUnknownCollapsedPathChangesNothing() {
        #expect(Self.collapsed(["/gone"]) == Self.collapsed([]))
    }

    @Test func collapsingDoesNotChangeTheAttentionCounts() {
        #expect(Self.collapsed(["/Users/h/Code"]).runningCount == Self.collapsed([]).runningCount)
    }
}

// MARK: - The project's home (#115)

extension SidebarModelTests {
    static func withHome(_ project: Project, _ home: SessionID?) -> Project {
        var copy = project
        copy.homeSessionID = home
        return copy
    }

    @Test func theHomeLeavesTheRowsAndBecomesTheSectionsHome() {
        let home = Fixtures.session("alpha", in: Self.alpha, activity: 1)
        let other = Fixtures.session("other", in: Self.alpha, activity: 9)
        let model = SidebarModel(projects: [Self.withHome(Self.alpha, home.id)], sessions: [other, home])
        #expect(model.sections[0].home?.id == home.id)
        #expect(model.sections[0].home?.name == "alpha")
        #expect(model.sections[0].rows.map(\.name) == ["other"])
    }

    @Test func theHeaderTagIsTheHomeElseAnIDNoSessionHas() {
        let home = Fixtures.session("alpha", in: Self.alpha)
        let other = Fixtures.session("other", in: Self.alpha)
        let homed = SidebarModel(projects: [Self.withHome(Self.alpha, home.id)], sessions: [home, other])
        #expect(homed.sections[0].headerTag == home.id)
        let plain = SidebarModel(projects: [Self.alpha, Self.beta], sessions: [home, other])
        let tags = plain.sections.map(\.headerTag)
        #expect(Set(tags).count == 2)
        #expect(!tags.contains(home.id) && !tags.contains(other.id))
        #expect(tags[0].host == Self.alpha.id.host)
    }

    @Test func aNilArchivedOrUnknownHomeLeavesTheRowsUnchanged() {
        let live = Fixtures.session("live", in: Self.alpha)
        let archived = Fixtures.session("gone", in: Self.alpha, status: .archived)
        let plain = SidebarModel(projects: [Self.alpha], sessions: [live, archived])
        #expect(plain.sections[0].home == nil)
        #expect(plain.sections[0].rows.map(\.name) == ["live"])
        let ghost = SessionID(host: live.id.host, local: "ghost")
        for id in [archived.id, ghost] {
            let model = SidebarModel(projects: [Self.withHome(Self.alpha, id)], sessions: [live, archived])
            #expect(model.sections[0].home == nil)
            #expect(model.sections[0].rows == plain.sections[0].rows)
        }
    }

    @Test func aHomeOfAnotherProjectIsIgnored() {
        let foreign = Fixtures.session("beta", in: Self.beta)
        let mine = Fixtures.session("mine", in: Self.alpha)
        let model = SidebarModel(projects: [Self.withHome(Self.alpha, foreign.id), Self.beta], sessions: [mine, foreign])
        #expect(model.sections[0].home == nil)
        #expect(model.sections[0].rows.map(\.name) == ["mine"])
        #expect(model.sections[1].rows.map(\.name) == ["beta"])
    }

    @Test func aProjectNameFilterKeepsTheHomeAndAllRows() {
        let home = Fixtures.session("alpha", in: Self.alpha)
        let other = Fixtures.session("other", in: Self.alpha)
        let model = SidebarModel(projects: [Self.withHome(Self.alpha, home.id)], sessions: [home, other], filter: "alph")
        #expect(model.sections[0].home?.id == home.id)
        #expect(model.sections[0].rows.map(\.name) == ["other"])
    }

    @Test func aProjectMatchKeepsAHomeOnlySection() {
        let home = Fixtures.session("alpha", in: Self.alpha)
        let model = SidebarModel(projects: [Self.withHome(Self.alpha, home.id)], sessions: [home], filter: "alph")
        #expect(model.sections.map(\.name) == ["alpha"])
        #expect(model.sections[0].home?.id == home.id)
        #expect(model.sections[0].rows.isEmpty)
    }

    @Test func anotherSessionsNameFilterDropsTheHomeButKeepsTheSection() {
        let home = Fixtures.session("main", in: Self.alpha)
        let other = Fixtures.session("login fix", in: Self.alpha)
        let model = SidebarModel(projects: [Self.withHome(Self.alpha, home.id)], sessions: [home, other], filter: "login")
        #expect(model.sections.map(\.name) == ["alpha"])
        #expect(model.sections[0].home == nil)
        #expect(model.sections[0].rows.map(\.name) == ["login fix"])
    }

    @Test func theHomesOwnNameMatchKeepsItAndTheSection() {
        let home = Fixtures.session("main", in: Self.alpha)
        let other = Fixtures.session("login fix", in: Self.alpha)
        let model = SidebarModel(projects: [Self.withHome(Self.alpha, home.id)], sessions: [home, other], filter: "main")
        #expect(model.sections.map(\.name) == ["alpha"])
        #expect(model.sections[0].home?.id == home.id)
        #expect(model.sections[0].rows.isEmpty)
    }

    @Test func aFilterMatchingNothingStillHidesTheSection() {
        let home = Fixtures.session("main", in: Self.alpha)
        let model = SidebarModel(projects: [Self.withHome(Self.alpha, home.id)], sessions: [home], filter: "zzz")
        #expect(model.sections.isEmpty)
    }

    @Test func quickSwitchPutsEachHomeFirst() {
        let home = Fixtures.session("home", in: Self.alpha, activity: 1)
        let root = Fixtures.session("zroot", in: Self.alpha, activity: 5)
        let wt = Self.worktree("wt", in: Self.alpha, path: "/w/wt", activity: 9)
        let other = Fixtures.session("other", in: Self.beta)
        let model = SidebarModel(projects: [Self.withHome(Self.alpha, home.id), Self.beta], sessions: [other, wt, root, home])
        #expect(model.quickSwitchOrder == [home.id, root.id, wt.id, other.id])
        #expect(model.quickSwitch.first?.name == "home")
    }

    @Test func quickSwitchStillCapsAtNineWithTheHomesIncluded() {
        let projects = (0..<5).map { Fixtures.project("p\($0)") }
        let sessions = projects.flatMap { [Fixtures.session("h-\($0.name)", in: $0), Fixtures.session("r-\($0.name)", in: $0)] }
        let withHomes = projects.map { project in Self.withHome(project, sessions.first { $0.name == "h-\(project.name)" }?.id) }
        let model = SidebarModel(projects: withHomes, sessions: sessions)
        #expect(model.quickSwitch.count == 9)
        #expect(model.quickSwitch.first?.name == "h-p0")
    }

    @Test func aCollapsedGroupSkipsItsHomeInQuickSwitch() {
        let a = Self.project("a", at: "/Users/h/Code/a")
        let m = Self.project("m", at: "/Users/h/Play/m")
        let homeA = Fixtures.session("home-a", in: a)
        let homeM = Fixtures.session("home-m", in: m)
        let model = SidebarModel(
            projects: [Self.withHome(a, homeA.id), Self.withHome(m, homeM.id)], sessions: [homeA, homeM],
            groupByParent: true, collapsedGroups: ["/Users/h/Code"], home: "/Users/h"
        )
        #expect(model.quickSwitch.map(\.name) == ["home-m"])
    }

    @Test func aLiveHomeIsLiftedBesideArchivedSessionsThatAreNotListed() {
        let home = Fixtures.session("home", in: Self.alpha)
        let archived = Fixtures.session("gone", in: Self.alpha, status: .archived)
        let model = SidebarModel(projects: [Self.withHome(Self.alpha, home.id)], sessions: [home, archived])
        #expect(model.sections[0].home?.id == home.id)
        #expect(model.sections[0].rows.isEmpty)
        #expect(model.quickSwitchOrder == [home.id])
    }

    @Test func theHomeStillSharesItsWorkspaceWithOtherRootSessions() {
        let home = Fixtures.session("home", in: Self.alpha)
        let sibling = Fixtures.session("sibling", in: Self.alpha)
        let model = SidebarModel(projects: [Self.withHome(Self.alpha, home.id)], sessions: [home, sibling])
        #expect(model.sections[0].home?.sharedWorkspace == true)
        #expect(model.sections[0].rows[0].sharedWorkspace == true)
        let alone = SidebarModel(projects: [Self.withHome(Self.alpha, home.id)], sessions: [home])
        #expect(alone.sections[0].home?.sharedWorkspace == false)
    }

    @Test func theHomeTakesPartInSectionEquality() {
        let home = Fixtures.session("home", in: Self.alpha)
        let with = SidebarModel(projects: [Self.withHome(Self.alpha, home.id)], sessions: [home])
        let without = SidebarModel(projects: [Self.alpha], sessions: [home])
        #expect(with != without)
        var unread = home
        unread.unread = true
        #expect(with != SidebarModel(projects: [Self.withHome(Self.alpha, home.id)], sessions: [unread]))
    }

    @Test func theAttentionRowsPutTheHomeFirstAndKeepOnlyTheBadge() {
        let home = Fixtures.session("alpha", in: Self.alpha, status: .running, activity: 1)
        let running = Fixtures.session("busy", in: Self.alpha, status: .running, activity: 9)
        let idle = Fixtures.session("idle", in: Self.alpha, activity: 5)
        let model = SidebarModel(projects: [Self.withHome(Self.alpha, home.id)], sessions: [running, idle, home])
        #expect(model.sections[0].rows(with: .running).map(\.name) == ["alpha", "busy"])
        #expect(model.sections[0].rows(with: .waiting).isEmpty)
    }

    @Test func anAttentionLabelNamesTheHomeOnceAsHome() {
        let home = Fixtures.session("alpha", in: Self.alpha, status: .running, activity: 1)
        let running = Fixtures.session("busy", in: Self.alpha, status: .running, activity: 9)
        let model = SidebarModel(projects: [Self.withHome(Self.alpha, home.id)], sessions: [running, home])
        let section = model.sections[0]
        #expect(section.rows(with: .running).map(section.attentionLabel(for:)) == ["alpha · Home", "alpha · busy"])
    }

    @Test func theAttentionPartsSplitTheProjectFromTheSessionOrHome() {
        let home = Fixtures.session("alpha", in: Self.alpha, status: .running, activity: 1)
        let running = Fixtures.session("busy", in: Self.alpha, status: .running, activity: 9)
        let model = SidebarModel(projects: [Self.withHome(Self.alpha, home.id)], sessions: [running, home])
        let section = model.sections[0]
        let parts = section.rows(with: .running).map(section.attentionParts(for:))
        #expect(parts.map(\.project) == ["alpha", "alpha"])
        #expect(parts.map(\.session) == ["Home", "busy"])
    }
}
