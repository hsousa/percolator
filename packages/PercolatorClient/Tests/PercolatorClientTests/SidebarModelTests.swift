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
        #expect(model.sections.first?.rows.last?.branch == "b-old")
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

    @Test func archivedSessionsAreHiddenUnlessTheProjectAsksForThem() {
        let live = Fixtures.session("live", in: Self.alpha)
        let archived = Fixtures.session("gone", in: Self.alpha, status: .archived)
        let hidden = SidebarModel(projects: [Self.alpha], sessions: [live, archived])
        #expect(hidden.sections.first?.rows.map(\.name) == ["live"])
        #expect(hidden.sections.first?.archivedCount == 1)
        let shown = SidebarModel(projects: [Self.alpha], sessions: [live, archived], showArchived: [Self.alpha.id])
        #expect(shown.sections.first?.rows.map(\.name) == ["live", "gone"])
        #expect(shown.sections.first?.rows.last?.isArchived == true)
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
        let model = SidebarModel(projects: [Self.alpha, Self.beta], sessions: [other, archived, worktree, root], showArchived: [Self.alpha.id])
        #expect(model.quickSwitchOrder == [root.id, worktree.id, other.id])
        #expect(model.quickSwitchOrder == model.sections.flatMap(\.rows).filter { !$0.isArchived }.map(\.id))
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
        let archivedNew = Fixtures.session("archived-new", in: Self.alpha, status: .archived, activity: 99)
        let wtB = Self.worktree("wt-b", in: Self.alpha, path: "/w/b", activity: 9)
        let wtA = Self.worktree("wt-a", in: Self.alpha, path: "/w/a", activity: 9)
        let rootB = Fixtures.session("root-b", in: Self.alpha, activity: 1)
        let rootA = Fixtures.session("root-a", in: Self.alpha, activity: 1)
        let model = SidebarModel(projects: [Self.alpha], sessions: [archivedNew, wtB, rootB, wtA, rootA], showArchived: [Self.alpha.id])
        #expect(model.sections[0].rows.map(\.name) == ["root-a", "root-b", "wt-a", "wt-b", "archived-new"])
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
        let model = SidebarModel(projects: [Self.alpha, Self.beta], sessions: [b, old, a], showArchived: [Self.alpha.id])
        #expect(model.quickSwitch.map(\.name) == ["alpha-one", "beta-one"])
        #expect(model.quickSwitch.map(\.id) == model.quickSwitchOrder)
    }
}
