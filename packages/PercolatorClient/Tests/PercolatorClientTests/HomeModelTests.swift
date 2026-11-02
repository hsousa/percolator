import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite struct HomeModelTests {
    static let alpha = Fixtures.project("alpha")
    static let beta = Fixtures.project("beta")

    static func withHome(_ project: Project, _ home: SessionID?) -> Project {
        var project = project
        project.homeSessionID = home
        return project
    }

    static func worktree(_ name: String, in project: Project, branch: String?, status: SessionStatus = .archived, activity: TimeInterval = 0) -> Session {
        Fixtures.session(
            name, in: project, status: status, activity: activity,
            workspace: .worktree(path: "/w/\(name)", branch: branch, baseRef: nil, owned: true)
        )
    }

    static func name(_ id: AccountID?) -> String { id.map { "acct:\($0)" } ?? "System" }

    @Test func historyListsOnlyTheProjectsArchivedSessionsNewestFirst() {
        let home = Fixtures.session("alpha", in: Self.alpha)
        let live = Fixtures.session("live", in: Self.alpha, activity: 100)
        let older = Self.worktree("older", in: Self.alpha, branch: "fix-a", activity: 1)
        let newer = Self.worktree("newer", in: Self.alpha, branch: nil, activity: 9)
        let foreign = Self.worktree("foreign", in: Self.beta, branch: "b", activity: 50)
        let model = HomeModel(
            project: Self.withHome(Self.alpha, home.id), sessions: [older, foreign, live, home, newer], accountName: Self.name
        )
        #expect(model.history.map(\.name) == ["newer", "older"])
        #expect(model.history.map(\.id) == [newer.id, older.id])
        #expect(model.history.map(\.branch) == [nil, "fix-a"])
        #expect(model.history.map(\.lastActivityAt) == [Date(timeIntervalSince1970: 9), Date(timeIntervalSince1970: 1)])
    }

    @Test func equalActivityOrdersByIDWhateverTheInputOrder() {
        let a = Self.worktree("a", in: Self.alpha, branch: nil, activity: 5)
        let b = Self.worktree("b", in: Self.alpha, branch: nil, activity: 5)
        for input in [[a, b], [b, a]] {
            #expect(HomeModel(project: Self.alpha, sessions: input, accountName: Self.name).history.map(\.name) == ["a", "b"])
        }
    }

    @Test func anArchivedHomeIsExcludedFromHistory() {
        let home = Fixtures.session("alpha", in: Self.alpha, status: .archived)
        let gone = Self.worktree("gone", in: Self.alpha, branch: nil)
        let model = HomeModel(project: Self.withHome(Self.alpha, home.id), sessions: [home, gone], accountName: Self.name)
        #expect(model.history.map(\.name) == ["gone"])
    }

    @Test func noArchivedSessionsGiveAnEmptyHistory() {
        let home = Fixtures.session("alpha", in: Self.alpha)
        #expect(HomeModel(project: Self.withHome(Self.alpha, home.id), sessions: [home], accountName: Self.name).history.isEmpty)
        #expect(HomeModel(project: Self.alpha, sessions: [], accountName: Self.name).history.isEmpty)
    }

    @Test func aRootHomeOmitsTheBranchDetail() {
        var project = Self.withHome(Self.alpha, nil)
        project.tint = "#1C7ED6"
        var home = Fixtures.session("alpha", in: project)
        home.accountID = "work"
        project.homeSessionID = home.id
        let model = HomeModel(project: project, sessions: [home], accountName: Self.name, trust: .trusted)
        #expect(model.title == "alpha")
        #expect(model.details.map(\.label) == ["Path", "Account", "Trust"])
        #expect(model.details.map(\.key) == [.path, .account, .trust])
        #expect(model.details.map(\.value) == ["/tmp/alpha", "acct:work", "Trusted"])
    }

    @Test func detailsFollowAWorktreeHomeAndUnknownTrust() {
        var home = Self.worktree("alpha", in: Self.alpha, branch: "main", status: .idle)
        home.accountID = nil
        let model = HomeModel(project: Self.withHome(Self.alpha, home.id), sessions: [home], accountName: Self.name)
        #expect(model.details.map(\.label) == ["Path", "Branch", "Account", "Trust"])
        // Stable keys (accessibility ids), never the localized label.
        #expect(model.details.map(\.key.rawValue) == ["path", "branch", "account", "trust"])
        #expect(model.details.map(\.value) == ["/w/alpha", "main", "System", "No commands"])
    }

    @Test func withoutAHomeTheDetailsUseTheProjectAndItsDefaultAccount() {
        var project = Self.alpha
        project.defaultAccountID = "team"
        let ghost = Self.withHome(project, SessionID(host: Fixtures.host, local: "ghost"))
        for candidate in [project, ghost] {
            let model = HomeModel(project: candidate, sessions: [], accountName: Self.name, trust: .changed)
            #expect(model.details.map(\.value) == ["/tmp/alpha", "acct:team", "Needs review"])
        }
    }

    @Test func aHomeOfAnotherProjectIsIgnored() {
        let foreign = Self.worktree("beta", in: Self.beta, branch: "b", status: .idle)
        let model = HomeModel(project: Self.withHome(Self.alpha, foreign.id), sessions: [foreign], accountName: Self.name)
        #expect(model.details.map(\.value) == ["/tmp/alpha", "System", "No commands"])
        #expect(model.history.isEmpty)
    }

    @Test func historyBranchFollowsSettingsModelsRule() throws {
        let rows = [
            Self.worktree("w", in: Self.alpha, branch: "feat"), Self.worktree("d", in: Self.alpha, branch: nil),
            Fixtures.session("r", in: Self.alpha, status: .archived)
        ]
        let model = HomeModel(project: Self.alpha, sessions: rows, accountName: Self.name)
        #expect(model.history.count == 3)
        for row in model.history {
            let session = try #require(rows.first { $0.id == row.id })
            #expect(row.branch == SettingsModel.branch(of: session))
        }
        #expect(SettingsModel.branch(of: rows[0]) == "feat")
        #expect(SettingsModel.branch(of: rows[2]) == nil)
    }
}
