import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `SidebarModel.footprint` is what `DaemonStore` compares instead of two whole models (#627): every edit that changes
/// the model must change the edited session's footprint, and a field the sidebar doesn't show must not.
@Suite(.timeLimit(.minutes(1))) struct SidebarFootprintTests {
    static let alpha = Fixtures.project("alpha")
    static let beta = Fixtures.project("beta")
    static let now = Date(timeIntervalSince1970: 1000)

    static let edits: [(String, @Sendable (inout Session) -> Void)] = [
        ("name", { $0.name = "renamed" }),
        ("unread", { $0.agents[0].unread = true }),
        ("stopped", { $0.status = .stopped }),
        ("running", { $0.status = .running }),
        ("archived", { $0.status = .archived }),
        ("pending", { $0.agents[0].pendingRequest = PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash") }),
        ("turn", { $0.agents[0].turnStartedAt = Date(timeIntervalSince1970: 7) }),
        ("git", { $0.git = GitSummary(branch: "main", additions: 3) }),
        ("limit", { $0.agents[0].limit = AgentLimit(kind: .session) }),
        ("used agent", { $0.agents[0].conversationID = "c" }),
        ("tasks", { $0.agents[0].runningTasks = 2 }),
        ("project", { $0.projectID = beta.id }),
        ("created", { $0.createdAt = Date(timeIntervalSince1970: 99) }),
        ("activity", { $0.lastActivityAt = Date(timeIntervalSince1970: 99) }),
        ("worktree", { $0.workspace = .worktree(path: "/w/x", branch: "x", baseRef: nil, owned: true) }),
        ("context", { $0.agents[0].context = ContextUsage(usedTokens: 10) }),
        ("account", { $0.agents[0].accountID = "work" }),
        ("outcome", { $0.agents[0].outcome = SessionOutcome(state: .done, summary: "ok", at: Date(timeIntervalSince1970: 5)) }),
        ("parent", { $0.parentID = SessionID(host: Fixtures.host, local: "s-o") }),
        ("plan", { $0.plan = SpawnPlan(id: "p", summary: "", items: [], requestedAt: .distantPast) }),
        ("tabs", { $0.browserTabs = [BrowserTab(id: BrowserTabID(host: Fixtures.host, local: "t"), url: "u")] }),
    ]

    private static func footprint(_ session: Session, _ layout: SidebarLayout) -> SidebarModel.Footprint? {
        SidebarModel.footprint(of: session, byActivity: layout.sessionSort == .recentActivity, now: now)
    }

    @Test(arguments: [SidebarLayout.empty, SidebarLayout(sessionSort: .recentActivity)])
    func everyEditThatChangesTheModelChangesTheFootprint(layout: SidebarLayout) {
        let edited = Fixtures.session("e", in: Self.alpha, created: 1, activity: 1)
        let others = [Fixtures.session("o", in: Self.alpha, created: 2, activity: 2), Fixtures.session("p", in: Self.beta, created: 3)]
        for (label, edit) in Self.edits {
            var changed = edited
            edit(&changed)
            let before = SidebarModel(projects: [Self.alpha, Self.beta], sessions: [edited] + others, layout: layout, now: Self.now)
            let after = SidebarModel(projects: [Self.alpha, Self.beta], sessions: [changed] + others, layout: layout, now: Self.now)
            if before != after {
                #expect(Self.footprint(edited, layout) != Self.footprint(changed, layout), "\(label)")
            }
        }
    }

    @Test func fieldsTheSidebarDoesNotShowLeaveTheFootprint() throws {
        let session = Fixtures.session("e", in: Self.alpha, created: 1, activity: 1)
        for label in ["context", "account", "tabs", "activity"] {
            var changed = session
            try #require(Self.edits.first { $0.0 == label }).1(&changed)
            #expect(changed != session, "\(label)")
            #expect(Self.footprint(session, .empty) == Self.footprint(changed, .empty), "\(label)")
        }
    }

    /// Every edit above meant to reach the sidebar does change the model, so the footprint check isn't vacuous.
    @Test func theShownEditsChangeTheModel() {
        let hidden: Set = ["context", "account", "tabs", "activity", "created"]
        let edited = Fixtures.session("e", in: Self.alpha, created: 1, activity: 1)
        let other = Fixtures.session("o", in: Self.alpha, created: 2, activity: 2)
        for (label, edit) in Self.edits where !hidden.contains(label) {
            var changed = edited
            edit(&changed)
            let before = SidebarModel(projects: [Self.alpha, Self.beta], sessions: [edited, other], now: Self.now)
            let after = SidebarModel(projects: [Self.alpha, Self.beta], sessions: [changed, other], now: Self.now)
            #expect(before != after, "\(label)")
        }
    }

    /// A new `Session` field fails this until it is classified: read by `SidebarModel` (then it goes into `Footprint`
    /// and gets an entry in `edits`) or not.
    @Test func everySessionFieldIsClassifiedForTheFootprint() {
        let inFootprint: Set = [
            "id", "projectID", "name", "workspace", "status", "agents", "createdAt", "lastActivityAt", "git", "parentID", "plan",
        ]
        let notShown: Set = [
            "terminals", "layout", "namePending", "retitle", "browserTabs", "simulatorTabs", "previewTabs", "panelTabs", "xcode", "spawnGrant", "startHead",
            "closedAgents", "parentAgentID", "workItem", "projectRequests",
        ]
        let fields = Set(Mirror(reflecting: Fixtures.session("e", in: Self.alpha)).children.compactMap(\.label))
        #expect(fields == inFootprint.union(notShown))
    }

    @Test func aSessionListedTwiceDoesNotShareItsFolderWithItself() {
        let alone = SidebarModelTests.worktree("alone", in: Self.alpha, path: "/w/alone")
        let model = SidebarModel(projects: [Self.alpha], sessions: [alone, alone])
        #expect(model.sections.first?.rows.map(\.sharedWorkspace) == [false])
    }

    @Test func anArchivedSessionHasNoFootprintWhateverItsFields() {
        var archived = Fixtures.session("e", in: Self.alpha, status: .archived)
        #expect(Self.footprint(archived, .empty) == nil)
        archived.name = "renamed"
        archived.agents[0].unread = true
        #expect(Self.footprint(archived, .empty) == nil)
    }

    @Test func sessionsSharingAFolderAreAllMarkedAndAnArchivedOneDoesNotCount() {
        let one = Fixtures.session("one", in: Self.alpha, created: 1)
        let two = Fixtures.session("two", in: Self.alpha, created: 2)
        let three = Fixtures.session("three", in: Self.alpha, created: 3)
        let alone = SidebarModelTests.worktree("alone", in: Self.alpha, path: "/w/alone")
        let gone = SidebarModelTests.worktree("gone", in: Self.alpha, path: "/w/alone", status: .archived)
        let elsewhere = SidebarModelTests.worktree("elsewhere", in: Self.beta, path: "/w/alone")
        let model = SidebarModel(projects: [Self.alpha, Self.beta], sessions: [one, two, three, alone, gone, elsewhere])
        let shared = Dictionary(uniqueKeysWithValues: model.sections.flatMap(\.rows).map { ($0.name, $0.sharedWorkspace) })
        #expect(shared == ["one": true, "two": true, "three": true, "alone": false, "elsewhere": false])
    }
}
