import Foundation
import PercolatorPanelsKit
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The My issues panel's toolbar (#1656): one source menu (scopes, then each project's views) and one filter menu.
@Suite(.timeLimit(.minutes(1))) struct MyIssuesToolbarTests {
    private static let state: JSONValue = .object(["kind": .string("state")])
    private static let refresh: JSONValue = .object(["kind": .string("refresh")])
    private static let search = (["search", "issues"], GhAnswer.json(MyIssuesPanelTests.searchJSON))
    private static let noPermission = GhAnswer.failed("gh: your token needs one of the following scopes: ['read:project']")

    private func render(
        _ gh: FakeCommands, _ state: [String: JSONValue] = [:], event: JSONValue = .object(["kind": .string("open")]), cache: URL? = nil
    ) throws -> JSONValue {
        let tree = try MyIssuesPanelTests().render(PrintedTree.input(event: event, state: state), gh, cache: cache)
        #expect(try PrintedTree.problems(tree).isEmpty)
        return tree
    }

    private func gh(views: GhAnswer) -> FakeCommands { FakeCommands([Self.search, (MyIssuesProjectTests.graphql, views)]) }
    private func source(_ tree: JSONValue) -> String? { PrintedTree.toolbar(tree, "source")?["value"]?.stringValue }

    @Test func everyListOffersTheViewsOfEachProjectInItsOwnSection() throws {
        let gh = gh(views: .json(MyIssuesProjectTests.viewsJSON))
        let tree = try render(gh)
        let picker = try #require(PrintedTree.toolbar(tree, "source"))
        #expect(picker["prominent"] == .bool(true) && picker["value"] == .string("assigned"))
        let options = picker["options"]?.arrayValue ?? []
        #expect(options.compactMap { $0["section"]?.stringValue } == ["Issues", "Issues", "Issues", "Roadmap", "Roadmap"])
        // The whole name when the menu is closed, the view's own under its project.
        #expect(options.compactMap { $0["title"]?.stringValue } == ["Assigned", "Created", "Mentioned", "Roadmap › Next", "Roadmap › All"])
        #expect(options.compactMap { $0["shortTitle"]?.stringValue } == ["Next", "All"])
        #expect(gh.calls.count == 2)
        // A stalled views call may not take the list down with it: only that one has a time limit.
        #expect(gh.requests.map { $0.timeout != nil } == [false, true])
    }

    @Test func theFilterMenuHoldsStateLabelSessionAndSortWithTheirDefaults() throws {
        let tree = try render(gh(views: .json(MyIssuesProjectTests.viewsJSON)), ["state": .string("closed")])
        let menu = try #require(PrintedTree.toolbar(tree, "filters"))
        #expect(menu["kind"] == .string("menu") && menu["symbol"]?.stringValue?.isEmpty == false)
        let items = menu["items"]?.arrayValue ?? []
        #expect(items.compactMap { $0["id"]?.stringValue } == ["state", "label", "hasSession", "sort"])
        // A sort hides nothing: it has no default, so it never counts as a filter.
        #expect(items.map { $0["default"] } == [.string("open"), .string(""), .bool(false), nil])
        #expect(items.first?["value"] == .string("closed"))
    }

    @Test func aSourceFetchesItsListAndATabFromBeforeItKeepsItsOwn() throws {
        for state in [["source": JSONValue.string("created")], ["scope": .string("created")], ["source": .string("created"), "scope": .string("project")]] {
            let gh = gh(views: .json(MyIssuesProjectTests.viewsJSON))
            #expect(source(try render(gh, state)) == "created")
            #expect(gh.calls.contains { $0.starts(with: ["search", "issues", "--author"]) })
        }
        for state in [["source": JSONValue.string("view:V2")], ["scope": .string("project"), "view": .string("V2")]] {
            let gh = FakeCommands(project: try MyIssuesProjectTests.page([MyIssuesProjectTests.issue(1)]))
            #expect(source(try render(gh, state)) == "view:V2")
        }
        for state in ["source": JSONValue.string("nonsense"), "scope": .number(3)] {
            #expect(source(try render(gh(views: .missing), [state.key: state.value])) == "assigned")
        }
        #expect(source(try render(gh(views: .missing), ["source": .string("repo")])) == "assigned", "no repository on GitHub")
    }

    @Test func withoutThePermissionOneEntryLeadsToIt() throws {
        let tree = try render(gh(views: Self.noPermission))
        #expect(PrintedTree.rows(tree).count == 2)
        #expect(PrintedTree.sources(tree) == ["assigned", "created", "mentioned", "projects"])
        #expect(PrintedTree.toolbar(tree, "source")?["options"]?.arrayValue?.last?["title"] == .string("GitHub Projects…"))
        let asked = try render(gh(views: Self.noPermission), ["source": .string("projects")])
        #expect(asked["body"]?["action"]?["action"]?["command"] == .string("gh auth refresh -s read:project"))
        #expect(source(asked) == "projects")
        // Allowed since, the entry's own value shows the first view.
        let allowed = FakeCommands(project: try MyIssuesProjectTests.page([MyIssuesProjectTests.issue(1)]))
        #expect(source(try render(allowed, ["source": .string("projects")])) == "view:V1")
    }

    @Test func aFailedViewsCallKeepsTheListAndTheLastViews() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let views = ["assigned", "created", "mentioned", "view:V1", "view:V2"]
        #expect(PrintedTree.sources(try render(gh(views: .json(MyIssuesProjectTests.viewsJSON)), cache: temp.url)) == views)
        for answer in [GhAnswer.failed("HTTP 502"), .json("<html>"), .json(#"{"data":{"viewer":null}}"#)] {
            let tree = try render(gh(views: answer), event: Self.refresh, cache: temp.url)
            #expect(PrintedTree.sources(tree) == views && PrintedTree.rows(tree).count == 2)
            #expect(tree["body"]?["header"] == nil, "the list itself was refreshed")
        }
        // Never fetched, the entry stands for them.
        #expect(PrintedTree.sources(try render(gh(views: .failed("HTTP 502")))).last == "projects")
        // A permission taken back takes them away.
        #expect(PrintedTree.sources(try render(gh(views: Self.noPermission), event: Self.refresh, cache: temp.url)).last == "projects")
    }

    @Test(arguments: ["7", "{}", #"{"views":3}"#, #"{"views":[null,{"id":7},{"id":"V1"}]}"#]) func hostileCachedViewsAreIgnored(text: String) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        _ = try render(gh(views: .json(MyIssuesProjectTests.viewsJSON)), cache: temp.url)
        try Data(text.utf8).write(to: temp.url.appending(path: "views.json"))
        let tree = try render(FakeCommands(), event: Self.state, cache: temp.url)
        #expect(PrintedTree.rows(tree).count == 2 && !PrintedTree.sources(tree).contains("view:V1"))
    }

    @Test func filtersFollowFromSourceToSourceAndNeverFetchViews() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let filters: [String: JSONValue] = ["state": .string("closed"), "label": .string("bug"), "hasSession": .bool(true)]
        _ = try render(gh(views: .json(MyIssuesProjectTests.viewsJSON)), ["state": .string("closed"), "label": .string("bug")], cache: temp.url)
        let quiet = FakeCommands()
        let same = try render(quiet, filters, event: Self.state, cache: temp.url)
        #expect(quiet.calls.isEmpty && PrintedTree.sources(same).contains("view:V1"))
        let project = FakeCommands(project: try MyIssuesProjectTests.page([MyIssuesProjectTests.issue(1)]))
        let view = try render(project, filters.merging(["source": .string("view:V1")]) { $1 }, event: Self.state, cache: temp.url)
        #expect(PrintedTree.toolbar(view, "label")?["value"] == .string("bug") && PrintedTree.toolbar(view, "hasSession")?["value"] == .bool(true))
        #expect(PrintedTree.toolbar(view, "state") == nil)
        let back = gh(views: .json(MyIssuesProjectTests.viewsJSON))
        let created = try render(back, filters.merging(["source": .string("created")]) { $1 }, event: Self.state, cache: temp.url)
        #expect(PrintedTree.toolbar(created, "state")?["value"] == .string("closed"))
        #expect(back.calls.contains { $0.starts(with: ["search", "issues", "--author", "@me", "--state", "closed"]) })
    }
}
