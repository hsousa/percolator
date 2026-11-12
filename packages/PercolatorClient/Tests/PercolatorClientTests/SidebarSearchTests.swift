import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The iOS sessions list's search (#434): what `SidebarModel.items(matching:branch:)` keeps.
@Suite(.timeLimit(.minutes(1))) struct SidebarSearchTests {
    typealias M = SidebarModelTests

    static func names(_ items: [SidebarModel.Item]) -> [String] {
        items.flatMap { item -> [String] in
            switch item {
            case .group(let header): ["[\(header.name)]"]
            case .project(let section): [section.name] + section.rows.map { "  \($0.name)" }
            }
        }
    }

    static let fixPairing = M.worktree("fix-pairing", in: M.alpha, path: "/w/fp")
    static let docs = M.worktree("docs", in: M.alpha, path: "/w/docs")
    static let lcov = M.worktree("lcov", in: M.beta, path: "/w/lcov")

    static func model() -> SidebarModel {
        SidebarModel(projects: [M.alpha, M.beta], sessions: [fixPairing, docs, lcov])
    }

    /// The fixtures' worktree branch is `b-<name>`.
    static func branch(_ row: SidebarModel.Row) -> String? { "b-\(row.name)" }

    @Test func anEmptyOrBlankQueryKeepsEverything() {
        let model = Self.model()
        #expect(model.items(matching: "", branch: Self.branch) == model.items)
        #expect(model.items(matching: "  \n", branch: Self.branch) == model.items)
    }

    @Test func aSessionNameMatchKeepsOnlyThatRowUnderItsProject() {
        let items = Self.model().items(matching: "PAIR", branch: Self.branch)
        #expect(Self.names(items) == ["alpha", "  fix-pairing"])
    }

    @Test func aProjectNameMatchKeepsAllItsSessions() {
        let items = Self.model().items(matching: "alph", branch: Self.branch)
        // Same creation time: the sidebar's id tie-break puts docs first.
        #expect(Self.names(items) == ["alpha", "  docs", "  fix-pairing"])
    }

    @Test func aBranchMatchKeepsTheRow() {
        let items = Self.model().items(matching: "b-lc", branch: Self.branch)
        #expect(Self.names(items) == ["beta", "  lcov"])
        #expect(Self.model().items(matching: "b-lc", branch: { _ in nil }).isEmpty)
    }

    @Test func diacriticsAndCaseAreIgnored() {
        let items = Self.model().items(matching: "DÓCS", branch: Self.branch)
        #expect(Self.names(items) == ["alpha", "  docs"])
    }

    @Test func noMatchLeavesNothing() {
        #expect(Self.model().items(matching: "zzz", branch: Self.branch).isEmpty)
    }

    @Test func aMatchingHomeKeepsItsProjectWithoutOtherRows() {
        var alpha = M.alpha
        let home = Fixtures.session("main", in: alpha)
        alpha.homeSessionID = home.id
        let model = SidebarModel(projects: [alpha], sessions: [home, Self.docs])
        let items = model.items(matching: "mai", branch: Self.branch)
        #expect(Self.names(items) == ["alpha"])
        guard case .project(let section) = items.first else { Issue.record("no project"); return }
        #expect(section.home?.id == home.id)
    }

    /// Groups: a header stays while a member project matches (or its own name does, keeping every member); empty and
    /// non-matching groups go.
    @Test func groupsStayOnlyWithAMatchingMemberOrName() {
        let model = M.groupedModel()
        #expect(Self.names(model.items(matching: "s-gam", branch: Self.branch)) == ["[Work]", "gamma", "  s-gamma"])
        #expect(Self.names(model.items(matching: "work", branch: Self.branch)) == ["[Work]", "gamma", "  s-gamma", "beta", "  s-beta"])
        #expect(Self.names(model.items(matching: "delta", branch: Self.branch)) == ["delta", "  s-delta"])
        #expect(Self.names(model.items(matching: "empty", branch: Self.branch)) == ["[Empty]"])
    }
}
