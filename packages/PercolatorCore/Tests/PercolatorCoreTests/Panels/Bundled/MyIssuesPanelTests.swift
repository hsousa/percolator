import Foundation
import PercolatorPanelsKit
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The bundled My issues panel (#1433), `BundledPanels/my-issues/my-issues.js` on the script runner: what it asks `gh` for, the tree it prints for each scope and filter, its actions and
/// its states when `gh` is missing, signed out or failing.
@Suite(.timeLimit(.minutes(1))) struct MyIssuesPanelTests {
    static let searchJSON = """
    [{"author":{"login":"sam"},"commentsCount":3,"labels":[{"color":"d73a4a","name":"bug"},{"color":"0e8a16","name":"mac"}],
      "number":42,"repository":{"name":"app","nameWithOwner":"me/app"},"state":"open","title":"Login fails on iPad",
      "updatedAt":"2026-12-18T09:30:00Z","url":"https://github.com/me/app/issues/42"},
     {"author":{"login":"kim"},"commentsCount":0,"labels":[],"number":7,"repository":{"name":"tool","nameWithOwner":"me/tool"},
      "state":"closed","title":"Crash on start","updatedAt":"2026-12-17T08:00:00Z","url":"https://github.com/me/tool/issues/7"}]
    """
    static let listJSON = """
    [{"author":{"login":"sam","name":"Sam"},"labels":[{"color":"1D76DB","name":"ios"}],"number":9,"state":"OPEN",
      "title":"Sync stalls","updatedAt":"2026-12-16T10:00:00Z","url":"https://github.com/me/app/issues/9"}]
    """
    static let labelsJSON = #"[{"color":"1d76db","name":"ios"},{"color":"f143ab","name":"accessibility"}]"#
    static let viewJSON = """
    {"assignees":[{"login":"me"}],"author":{"login":"sam"},"body":"Tapping Sign In does nothing.","createdAt":"2026-12-01T09:00:00Z",
     "labels":[{"color":"d73a4a","name":"bug"}],"milestone":{"title":"26.7"},"number":42,"state":"OPEN","title":"Login fails on iPad",
     "updatedAt":"2026-12-18T09:30:00Z","url":"https://github.com/me/app/issues/42"}
    """
    static let repo = "git@github.com:me/app.git"

    static let script = BundledPanels.sourceTree.appending(path: "my-issues/my-issues.js")
    static let viewFields = "assignees,author,body,createdAt,labels,milestone,number,state,title,updatedAt,url"

    /// Runs the script; a run that fails or prints no JSON fails the test.
    func render(_ input: Data, _ gh: FakeCommands, cache: URL? = nil) throws -> JSONValue {
        let source = try String(contentsOf: Self.script, encoding: .utf8)
        let outcome = PanelScript.run(source: source, name: Self.script.path, stdin: input, cache: cache, commands: gh)
        #expect(outcome.status == 0, "\(String(decoding: outcome.error, as: UTF8.self))")
        return try JSONDecoder().decode(JSONValue.self, from: outcome.output)
    }

    // MARK: - Scopes

    @Test(arguments: [("assigned", "--assignee"), ("created", "--author"), ("mentioned", "--mentions")])
    func eachHostScopeSearchesAllOfGitHub(scope: String, flag: String) async throws {
        let gh = FakeCommands([(["search", "issues"], .json(Self.searchJSON))])
        let tree = try render(PrintedTree.input(state: ["scope": .string(scope)]), gh)
        #expect(try PrintedTree.problems(tree).isEmpty)
        let call = try #require(gh.calls.first)
        #expect(call.starts(with: ["search", "issues", flag, "@me", "--state", "open"]))
        #expect(call.contains("--json") && !call.contains("-R"))
        // Grouped by repository, newest first as gh sorted them.
        let sections = tree["body"]?["sections"]?.arrayValue ?? []
        #expect(sections.compactMap { $0["title"]?.stringValue } == ["me/app", "me/tool"])
    }

    @Test func aRowCarriesTheIssueAndItsLabelColours() async throws {
        let gh = FakeCommands([(["search", "issues"], .json(Self.searchJSON))])
        let tree = try render(PrintedTree.input(), gh)
        let row = try #require(PrintedTree.rows(tree).first)
        #expect(row["id"] == .string("me/app#42"))
        #expect(row["title"] == .string("Login fails on iPad"))
        #expect(row["subtitle"]?.stringValue?.contains("#42") == true && row["subtitle"]?.stringValue?.contains("sam") == true)
        #expect(row["badges"]?.arrayValue?.compactMap { $0["tint"]?.stringValue } == ["#D73A4A", "#0E8A16"])
        #expect(row["badges"]?.arrayValue?.compactMap { $0["text"]?.stringValue } == ["bug", "mac"])
        #expect(row["lazyDetail"] == .bool(true))
        let accessories = row["accessories"]?.arrayValue ?? []
        #expect(accessories.contains { $0["kind"] == .string("date") && $0["value"] == .string("2026-12-18T09:30:00Z") })
        #expect(accessories.contains { $0["kind"] == .string("count") && $0["value"] == .number(3) })
        // A closed issue reads differently from an open one.
        let closed = try #require(PrintedTree.rows(tree).last)
        #expect(closed["icon"] != row["icon"])
        // The tab's badge counts the open issues shown.
        #expect(tree["badge"]?["text"] == .string("2"))
    }

    @Test func aFullPageBadgesAsMoreAndOtherStatesHaveNoBadge() async throws {
        let many = (1...100).map { n in
            #"{"number":\#(n),"title":"I\#(n)","url":"https://github.com/me/app/issues/\#(n)","repository":{"nameWithOwner":"me/app"},"state":"open"}"#
        }
        let full = try render(PrintedTree.input(), FakeCommands([(["search", "issues"], .json("[\(many.joined(separator: ","))]"))]))
        #expect(full["badge"]?["text"] == .string("100+"))
        let closed = try render(PrintedTree.input(state: ["state": .string("closed")]), FakeCommands([(["search", "issues"], .json(Self.searchJSON))]))
        #expect(closed["badge"] == nil)
    }

    private func issues(_ count: Int) -> String {
        let all = (1...count).map { n in
            #"{"number":\#(n),"title":"I\#(n)","url":"https://github.com/me/app/issues/\#(n)","repository":{"nameWithOwner":"me/app"},"state":"open","labels":[{"name":"bug"}]}"#
        }
        return "[\(all.joined(separator: ","))]"
    }

    /// What the panel says over its list, or in place of an empty one.
    private func said(_ tree: JSONValue) -> String {
        (tree["body"]?["header"]?.arrayValue?.first?["text"] ?? tree["body"]?["message"])?.stringValue ?? ""
    }

    /// Filtering a list GitHub cut short says so (#1692), also when nothing matches, and asks GitHub nothing more.
    @Test(arguments: [
        ("repo", "open", "", "Only the 100 newest open issues were searched."),
        ("repo", "all", "", "Only the 100 newest issues were searched."),
        ("repo", "all", "bug", "Only the 100 newest issues with this label were searched."),
        ("assigned", "closed", "", "Only the 100 most recently updated closed issues were searched."),
    ]) func aListCutAtTheLimitSaysSo(source: String, state: String, label: String, note: String) throws {
        let values: [String: JSONValue] = ["source": .string(source), "state": .string(state), "label": .string(label)]
        for (count, isCut) in [(99, false), (100, true)] {
            let temp = try TempDir()
            defer { temp.remove() }
            let gh = FakeCommands([(["label", "list"], .json("[]")), (["search", "issues"], .json(issues(count)))], repo: issues(count))
            let whole = try render(PrintedTree.input(state: values, repo: Self.repo), gh, cache: temp.url)
            #expect(try PrintedTree.problems(whole).isEmpty)
            #expect(PrintedTree.rows(whole).count == count && said(whole) == (isCut ? note : ""))
            for filter in [["query": JSONValue.string("1079")], ["hasSession": .bool(true)]] {
                let quiet = FakeCommands(fallback: .failed("rate limited"))
                let event: JSONValue = .object(["kind": .string("state")])
                let none = try render(PrintedTree.input(event: event, state: values.merging(filter) { $1 }, repo: Self.repo), quiet, cache: temp.url)
                #expect(quiet.calls.isEmpty && none["body"]?["kind"] == .string("empty"))
                #expect(said(none).hasPrefix("No issues match") && said(none).hasSuffix(note) == isCut, "\(said(none))")
            }
        }
    }

    /// The parents listed beside a label's issues aren't what GitHub cut.
    @Test func parentsLoadedForALabelNeverCountTowardsTheLimit() throws {
        let rare = Self.listJSON.replacingOccurrences(of: #""ios""#, with: #""rare""#).replacingOccurrences(of: #""number":9"#, with: #""number":900"#)
        let gh = FakeCommands([(["label", "list"], .json("[]"))], repo: rare.dropLast() + "," + issues(100).dropFirst())
        let tree = try render(PrintedTree.input(state: ["source": .string("repo"), "label": .string("rare")], repo: Self.repo), gh)
        #expect(PrintedTree.rows(tree).count == 1 && said(tree).isEmpty)
    }

    @Test func thisRepoListsTheSessionsRepositoryWithItsLabels() async throws {
        let gh = FakeCommands([(["label", "list"], .json(Self.labelsJSON))], repo: Self.listJSON)
        let tree = try render(PrintedTree.input(state: ["scope": .string("repo")], repo: Self.repo), gh)
        #expect(try PrintedTree.problems(tree).isEmpty)
        let list = try #require(gh.calls.first(where: FakeCommands.isRepoList))
        #expect(FakeProject.value("owner", in: list) == "me" && FakeProject.value("name", in: list) == "app")
        #expect(FakeProject.value("query", in: list)?.contains("states: [OPEN]") == true)
        #expect(gh.calls.contains { $0.starts(with: ["label", "list", "-R", "github.com/me/app"]) })
        #expect(PrintedTree.toolbar(tree, "source")?["value"] == .string("repo"))
        #expect(PrintedTree.sources(tree) == ["assigned", "created", "mentioned", "repo", "projects"])
        let labels = try #require(PrintedTree.toolbar(tree, "label"))
        #expect(labels["options"]?.arrayValue?.compactMap { $0["value"]?.stringValue } == ["", "accessibility", "ios"])
        #expect(PrintedTree.rows(tree).first?["id"] == .string("me/app#9"))
        #expect(PrintedTree.rows(tree).first?["badges"]?.arrayValue?.first?["tint"] == .string("#1D76DB"))
    }

    @Test func withoutAGitHubRepositoryThereIsNoRepoScopeAndAStoredOneFallsBack() async throws {
        for repo in [nil, "/Users/me/bare.git", "not a remote", "git@gitlab.com:group/app.git", "github-work:me/app"] as [String?] {
            let gh = FakeCommands([(["search", "issues"], .json(Self.searchJSON))])
            let tree = try render(PrintedTree.input(state: ["scope": .string("repo")], repo: repo), gh)
            #expect(PrintedTree.toolbar(tree, "source")?["value"] == .string("assigned"))
            #expect(PrintedTree.sources(tree) == ["assigned", "created", "mentioned", "projects"])
            #expect(gh.calls.first?.starts(with: ["search", "issues", "--assignee", "@me"]) == true)
        }
    }

    // MARK: - Filters

    @Test func stateAndLabelReachGhButTheFilterNeverDoes() async throws {
        let gh = FakeCommands([(["search", "issues"], .json("[]"))])
        _ = try render(PrintedTree.input(state: [
            "state": .string("closed"), "label": .string("bug"), "query": .string("--web crash"),
        ]), gh)
        let call = try #require(gh.calls.first)
        #expect(call.starts(with: ["search", "issues", "--assignee", "@me", "--state", "closed"]))
        let label = try #require(call.firstIndex(of: "--label"))
        #expect(call[label + 1] == "bug")
        #expect(!call.contains("--web crash") && !call.contains("--"))
        // GitHub's search ignores a label's case: what it found is shown.
        let found = try render(PrintedTree.input(state: ["label": .string("BUG")]), FakeCommands([(["search", "issues"], .json(Self.searchJSON))]))
        #expect(PrintedTree.rows(found).count == 2)

        let all = FakeCommands([(["label", "list"], .json("[]"))], repo: "[]")
        _ = try render(PrintedTree.input(state: ["scope": .string("repo"), "state": .string("all"), "query": .string("sync")], repo: Self.repo), all)
        let list = try #require(all.calls.first(where: FakeCommands.isRepoList))
        #expect(!list.joined().contains("states:") && !list.joined().contains("labels: [") && !list.joined().contains("sync"))
        let labelled = FakeCommands([(["label", "list"], .json("[]"))], repo: "[]")
        _ = try render(PrintedTree.input(state: ["scope": .string("repo"), "state": .string("closed"), "label": .string("a \"b\"")], repo: Self.repo), labelled)
        let narrowed = try #require(labelled.calls.first(where: FakeCommands.isRepoList))
        // The label is a variable, never part of the query's text.
        #expect(FakeProject.value("label", in: narrowed) == "a \"b\"" && narrowed.joined().contains("labels: [$label]"))
        #expect(narrowed.joined().contains("states: [CLOSED]"))
        // Searching all states never passes --state to `gh search`, which has no "all".
        let host = FakeCommands([(["search", "issues"], .json("[]"))])
        _ = try render(PrintedTree.input(state: ["state": .string("all")]), host)
        #expect(host.calls.first?.contains("--state") == false)
    }

    @Test func theFilterMatchesPartsOfWordsAcrossTitleNumberLabelsAndAuthorWithoutFetching() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        _ = try render(PrintedTree.input(), FakeCommands([(["search", "issues"], .json(Self.searchJSON))]), cache: temp.url)
        let state: JSONValue = .object(["kind": .string("state")])
        for (text, ids) in [("log", ["me/app#42"]), ("LOGIN ipad", ["me/app#42"]), ("#7", ["me/tool#7"]), ("kim", ["me/tool#7"]),
                            ("bu", ["me/app#42"]), ("tool cra", ["me/tool#7"]), ("nothing", [])] {
            let gh = FakeCommands(fallback: .failed("rate limited"))
            let tree = try render(PrintedTree.input(event: state, state: ["query": .string(text)]), gh, cache: temp.url)
            #expect(gh.calls.isEmpty, "\(text) fetched")
            #expect(PrintedTree.rows(tree).compactMap { $0["id"]?.stringValue } == ids, "\(text)")
            // The badge keeps counting what was fetched.
            #expect(tree["badge"]?["text"] == .string("2"))
        }
    }

    @Test func aToolbarChangeFetchesAMissingListAndShowsAnOldOneAsStale() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let state: JSONValue = .object(["kind": .string("state")])
        // Another scope's list was never fetched.
        let created = FakeCommands([(["search", "issues"], .json(Self.searchJSON))])
        _ = try render(PrintedTree.input(event: state, state: ["scope": .string("created")]), created, cache: temp.url)
        #expect(created.calls.contains { $0.starts(with: ["search", "issues", "--author"]) })
        // A list older than five minutes.
        let file = temp.url.appending(path: "lists.json")
        let old = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: #""at":"#, with: #""at":1,"was":"#)
        try Data(old.utf8).write(to: file)
        // Typing in the filter never fetches, however old the list.
        let typing = FakeCommands(fallback: .failed("rate limited"))
        let filtered = try render(PrintedTree.input(event: state, state: ["scope": .string("created"), "query": .string("cra")]), typing, cache: temp.url)
        #expect(typing.calls.isEmpty && filtered["stale"] == nil)
        #expect(PrintedTree.rows(filtered).compactMap { $0["id"]?.stringValue } == ["me/tool#7"])
        // Switching to another list and back to the old one shows it at once; Percolator then refreshes the tab.
        _ = try render(PrintedTree.input(event: state), FakeCommands([(["search", "issues"], .json(Self.searchJSON))]), cache: temp.url)
        let again = FakeCommands(fallback: .failed("rate limited"))
        let back = try render(PrintedTree.input(event: state, state: ["scope": .string("created")]), again, cache: temp.url)
        #expect(again.calls.isEmpty && back["stale"] == .bool(true) && PrintedTree.rows(back).count == 2)
        // A refresh always fetches.
        let refresh = FakeCommands([(["search", "issues"], .json(Self.searchJSON))])
        _ = try render(PrintedTree.input(event: .object(["kind": .string("refresh")]), state: ["scope": .string("created")]), refresh, cache: temp.url)
        #expect(refresh.calls.contains { $0.starts(with: ["search", "issues", "--author"]) })
    }

    @Test func openingShowsTheLastListAsStaleAndAFailedRefreshKeepsIt() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let gh = FakeCommands([(["search", "issues"], .json(Self.searchJSON))])
        #expect(try render(PrintedTree.input(), gh, cache: temp.url)["stale"] == nil)
        let offline = FakeCommands(fallback: .failed("no network"))
        let opened = try render(PrintedTree.input(), offline, cache: temp.url)
        #expect(offline.calls.isEmpty && opened["stale"] == .bool(true) && PrintedTree.rows(opened).count == 2)
        let refresh: JSONValue = .object(["kind": .string("refresh")])
        let kept = try render(PrintedTree.input(event: refresh), offline, cache: temp.url)
        #expect(PrintedTree.rows(kept).count == 2 && kept["stale"] == nil)
        #expect(kept["body"]?["header"]?.arrayValue?.first?["text"]?.stringValue?.contains("no network") == true)
        // The person's own Retry or Refresh says what went wrong instead.
        #expect(try render(PrintedTree.input(event: .object(["kind": .string("reload")])), offline, cache: temp.url)["body"]?["kind"] == .string("error"))
    }

    /// The run that first showed an old list may be cut short by the next one: until the refresh, every run says it is old.
    @Test func anOldListStaysStaleUntilItsRefresh() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let gh = FakeCommands([(["search", "issues"], .json(Self.searchJSON)), (["issue", "view"], .json(Self.viewJSON))])
        func run(_ kind: String, _ extra: [String: JSONValue] = [:], state: [String: JSONValue] = [:]) throws -> JSONValue? {
            let event = JSONValue.object(["kind": .string(kind)].merging(extra) { $1 })
            return try render(PrintedTree.input(event: event, state: state), gh, cache: temp.url)["stale"]
        }
        _ = try run("refresh")
        #expect(try run("open") == .bool(true))
        #expect(try run("state", state: ["query": .string("cra")]) == .bool(true))
        #expect(try run("detail", ["row": .string("me/app#42")]) == .bool(true))
        // Sessions alone fetch nothing, so the refresh is still to come.
        #expect(try run("refresh", ["on": .array([.string("workItems")])]) == nil)
        #expect(try run("state") == .bool(true))
        #expect(try run("refresh") == nil)
        #expect(try run("state") == nil)
        #expect(try run("detail", ["row": .string("me/app#42")]) == nil)
    }

    /// A cached list that can't be read is fetched, not shown.
    @Test func openingWithAnUnreadableCachedListFetches() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let gh = FakeCommands([(["search", "issues"], .json(Self.searchJSON))])
        _ = try render(PrintedTree.input(), gh, cache: temp.url)
        let file = temp.url.appending(path: "lists.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        try Data(text.replacingOccurrences(of: #""issues":"#, with: #""issues":"<html>","was":"#).utf8).write(to: file)
        let tree = try render(PrintedTree.input(), gh, cache: temp.url)
        #expect(PrintedTree.rows(tree).count == 2 && tree["stale"] == nil && gh.calls.count { $0.first == "search" } == 2)
    }

    @Test func unknownStateValuesFallBackToDefaults() async throws {
        let gh = FakeCommands([(["search", "issues"], .json("[]"))])
        let tree = try render(PrintedTree.input(state: ["scope": .string("everything"), "state": .number(3), "label": .bool(true)]), gh)
        #expect(gh.calls.first?.starts(with: ["search", "issues", "--assignee", "@me", "--state", "open"]) == true)
        #expect(gh.calls.first?.contains("--label") == false)
        #expect(PrintedTree.toolbar(tree, "state")?["value"] == .string("open"))
    }

    @Test func theLabelPickerOutsideARepoOffersTheShownLabelsAndKeepsTheChosenOne() async throws {
        let gh = FakeCommands([(["search", "issues"], .json(Self.searchJSON))])
        let tree = try render(PrintedTree.input(state: ["label": .string("perf")]), gh)
        let options = PrintedTree.toolbar(tree, "label")?["options"]?.arrayValue?.compactMap { $0["value"]?.stringValue }
        #expect(options == ["", "bug", "mac", "perf"])
        #expect(PrintedTree.toolbar(tree, "label")?["value"] == .string("perf"))
        #expect(!gh.calls.contains { $0.starts(with: ["label", "list"]) })
    }

    // MARK: - Sort

    /// Two repositories whose issues interleave differently under each sort.
    static let sortJSON = """
    [{"commentsCount":1,"createdAt":"2026-12-01T00:00:00Z","number":3,"repository":{"nameWithOwner":"me/app"},"state":"open",
      "title":"A3","updatedAt":"2026-12-18T00:00:00Z","url":"https://github.com/me/app/issues/3"},
     {"commentsCount":9,"createdAt":"2026-12-15T00:00:00Z","number":20,"repository":{"nameWithOwner":"me/tool"},"state":"open",
      "title":"T20","updatedAt":"2026-12-17T00:00:00Z","url":"https://github.com/me/tool/issues/20"},
     {"commentsCount":0,"createdAt":"2026-12-10T00:00:00Z","number":50,"repository":{"nameWithOwner":"me/app"},"state":"open",
      "title":"A50","updatedAt":"2026-12-16T00:00:00Z","url":"https://github.com/me/app/issues/50"},
     {"commentsCount":2,"number":5,"repository":{"nameWithOwner":"me/tool"},"state":"open",
      "title":"T5","updatedAt":"2026-12-15T00:00:00Z","url":"https://github.com/me/tool/issues/5"}]
    """

    @Test(arguments: [
        ("updated", ["me/app", "me/tool"], ["me/app#3", "me/app#50", "me/tool#20", "me/tool#5"]),
        // T5 has no creation date: it sorts last.
        ("created", ["me/tool", "me/app"], ["me/tool#20", "me/tool#5", "me/app#50", "me/app#3"]),
        ("number", ["me/app", "me/tool"], ["me/app#50", "me/app#3", "me/tool#20", "me/tool#5"]),
        ("comments", ["me/tool", "me/app"], ["me/tool#20", "me/tool#5", "me/app#3", "me/app#50"]),
    ])
    func eachSortOrdersRowsNewestOrHighestFirstAndSectionsByTheirFirstRow(sort: String, sections: [String], ids: [String]) throws {
        let gh = FakeCommands([(["search", "issues"], .json(Self.sortJSON))])
        let tree = try render(PrintedTree.input(state: ["sort": .string(sort)]), gh)
        #expect(try PrintedTree.problems(tree).isEmpty)
        #expect(tree["body"]?["sections"]?.arrayValue?.compactMap { $0["title"]?.stringValue } == sections)
        #expect(PrintedTree.rows(tree).compactMap { $0["id"]?.stringValue } == ids)
        #expect(PrintedTree.toolbar(tree, "sort")?["value"] == .string(sort))
        // gh is asked for the creation date and never told the sort.
        let call = try #require(gh.calls.first)
        let fields = try #require(call.firstIndex(of: "--json").map { call[$0 + 1] })
        #expect(fields.split(separator: ",").contains("createdAt"))
        #expect(!call.contains(sort) || sort == "updated")
    }

    @Test func thePickerDefaultsToUpdatedAndTheRowDateFollowsTheSort() throws {
        let gh = FakeCommands([(["search", "issues"], .json(Self.sortJSON))])
        let tree = try render(PrintedTree.input(state: ["sort": .string("oldest")]), gh)
        let picker = try #require(PrintedTree.toolbar(tree, "sort"))
        #expect(picker["kind"] == .string("picker"))
        #expect(picker["value"] == .string("updated"))
        #expect(picker["options"]?.arrayValue?.compactMap { $0["value"]?.stringValue } == ["updated", "created", "number", "comments"])
        let date = { (row: JSONValue?) in row?["accessories"]?.arrayValue?.first { $0["kind"] == .string("date") }?["value"] }
        #expect(date(PrintedTree.rows(tree).first) == .string("2026-12-18T00:00:00Z"))
        let created = try render(PrintedTree.input(state: ["sort": .string("created")]), FakeCommands([(["search", "issues"], .json(Self.sortJSON))]))
        #expect(date(PrintedTree.rows(created).first) == .string("2026-12-15T00:00:00Z"))
    }

    @Test func thisRepoHasNoCommentsSortAndAStoredOneFallsBackToUpdated() throws {
        let json = """
        [{"createdAt":"2026-12-01T00:00:00Z","number":1,"state":"OPEN","title":"Old","updatedAt":"2026-12-18T00:00:00Z","url":"https://github.com/me/app/issues/1"},
         {"createdAt":"2026-12-10T00:00:00Z","number":2,"state":"OPEN","title":"New","updatedAt":"2026-12-12T00:00:00Z","url":"https://github.com/me/app/issues/2"}]
        """
        for (sort, value, ids) in [("comments", "updated", ["me/app#1", "me/app#2"]), ("created", "created", ["me/app#2", "me/app#1"])] {
            let gh = FakeCommands([(["label", "list"], .json("[]"))], repo: json)
            let tree = try render(PrintedTree.input(state: ["scope": .string("repo"), "sort": .string(sort)], repo: Self.repo), gh)
            let picker = try #require(PrintedTree.toolbar(tree, "sort"))
            #expect(picker["value"] == .string(value))
            #expect(picker["options"]?.arrayValue?.compactMap { $0["value"]?.stringValue } == ["updated", "created", "number"])
            #expect(PrintedTree.rows(tree).compactMap { $0["id"]?.stringValue } == ids)
            #expect(gh.calls.first(where: FakeCommands.isRepoList)?.joined().contains("createdAt") == true)
        }
    }

    @Test func changingTheSortReusesTheListHoweverOld() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        _ = try render(PrintedTree.input(), FakeCommands([(["search", "issues"], .json(Self.sortJSON))]), cache: temp.url)
        // Older than the five minutes a toolbar change otherwise trusts.
        let file = temp.url.appending(path: "lists.json")
        let old = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: #""at":"#, with: #""at":1,"was":"#)
        try Data(old.utf8).write(to: file)
        let state: JSONValue = .object(["kind": .string("state")])
        for sort in ["number", "comments", "created", "updated"] {
            let gh = FakeCommands(fallback: .failed("rate limited"))
            let tree = try render(PrintedTree.input(event: state, state: ["sort": .string(sort)]), gh, cache: temp.url)
            #expect(gh.calls.isEmpty, "\(sort) fetched")
            #expect(PrintedTree.rows(tree).count == 4)
        }
        let number = try render(PrintedTree.input(event: state, state: ["sort": .string("number")]), FakeCommands(fallback: .failed("x")), cache: temp.url)
        #expect(PrintedTree.rows(number).first?["id"] == .string("me/app#50"))
    }

    // MARK: - Actions

    @Test func eachRowOffersOpenStartAskAndInsert() async throws {
        let gh = FakeCommands([(["search", "issues"], .json(Self.searchJSON))])
        let tree = try render(PrintedTree.input(), gh)
        let row = try #require(PrintedTree.rows(tree).first)
        #expect(row["actions"]?.arrayValue?.first?["action"]?["verb"] == .string("open.url"))
        #expect(PrintedTree.action(row, verb: "open.url")?["url"] == .string("https://github.com/me/app/issues/42"))
        let start = try #require(PrintedTree.action(row, verb: "session.create"))
        #expect(start["remote"] == .string("https://github.com/me/app"))
        #expect(start["prompt"] == .string("Work on #42: Login fails on iPad\nhttps://github.com/me/app/issues/42"))
        #expect(start["autoName"] == nil, "the project's setting decides")
        #expect(PrintedTree.action(row, verb: "agent.prompt")?["text"]?.stringValue?.contains("https://github.com/me/app/issues/42") == true)
        #expect(PrintedTree.action(row, verb: "composer.insert")?["text"] == .string("me/app#42 https://github.com/me/app/issues/42"))
    }

    // MARK: - The session an issue has (#1649)

    private static func onIssue(_ session: String, _ url: String) -> JSONValue {
        .object(["session": .string(session), "tracker": .string("github"), "reference": .string("#42"), "url": .string(url)])
    }

    @Test func anIssueWithASessionShowsItInTheRowAndTheDetail() throws {
        let gh = FakeCommands([(["search", "issues"], .json(Self.searchJSON)), (["issue", "view"], .json(Self.viewJSON))])
        // The most recently active comes first; an item of another repository or tracker never matches.
        let items = [
            Self.onIssue("h:else", "https://github.com/me/other/issues/42"), Self.onIssue("h:new", "https://github.com/me/app/issues/42"),
            Self.onIssue("h:old", "https://github.com/me/app/issues/42"),
        ]
        let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#42")])
        let tree = try render(PrintedTree.input(event: event, workItems: items), gh)
        #expect(try PrintedTree.problems(tree).isEmpty)
        let row = try #require(PrintedTree.rows(tree).first)
        let detail = try #require(row["detail"])
        for owner in [row, detail] {
            #expect(PrintedTree.action(owner, verb: "session.open")?["session"] == .string("h:new"))
            #expect(PrintedTree.action(owner, verb: "session.create") == nil)
            #expect(owner["actions"]?.arrayValue?.compactMap { $0["title"]?.stringValue }
                == ["Open in Browser", "Show Session", "Ask Agent", "Insert Reference"])
        }
        #expect(row["badges"]?.arrayValue?.compactMap { $0["text"]?.stringValue } == ["Session", "bug", "mac"])
        // The other issue has none.
        let other = try #require(PrintedTree.rows(tree).last)
        #expect(PrintedTree.action(other, verb: "session.create") != nil && PrintedTree.action(other, verb: "session.open") == nil)
        #expect(other["badges"] == nil)
    }

    /// The script compares addresses only: they must agree with `isSameItem` for every address gh or a prompt can give.
    @Test(arguments: ["https://github.com/me/app/issues/42", "https://github.com/ME/App/issues/42", "https://github.com/me/app/issues/4", "https://github.com/me/app2/issues/42"])
    func theScriptMatchesAsIsSameItemDoes(address: String) throws {
        let item = try #require(WorkItemRecognizer.item(for: address))
        let listed = try #require(WorkItemRecognizer.item(for: "https://github.com/me/app/issues/42"))
        let tree = try render(PrintedTree.input(workItems: [Self.onIssue("h:s", item.url)]), FakeCommands([(["search", "issues"], .json(Self.searchJSON))]))
        let row = try #require(PrintedTree.rows(tree).first)
        #expect((PrintedTree.action(row, verb: "session.open") != nil) == item.isSameItem(as: listed))
    }

    @Test func theToggleShowsOnlyIssuesWithASessionWithoutFetching() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let items = [Self.onIssue("h:s", "https://github.com/me/app/issues/42")]
        let all = try render(PrintedTree.input(workItems: items), FakeCommands([(["search", "issues"], .json(Self.searchJSON))]), cache: temp.url)
        #expect(PrintedTree.toolbar(all, "hasSession")?["kind"] == .string("toggle"))
        #expect(PrintedTree.toolbar(all, "hasSession")?["value"] == .bool(false))
        #expect(PrintedTree.rows(all).count == 2)

        let gh = FakeCommands()
        let state: JSONValue = .object(["kind": .string("state")])
        let on = try render(PrintedTree.input(event: state, state: ["hasSession": .bool(true)], workItems: items), gh, cache: temp.url)
        #expect(gh.calls.isEmpty)
        #expect(PrintedTree.toolbar(on, "hasSession")?["value"] == .bool(true))
        #expect(PrintedTree.rows(on).compactMap { $0["id"]?.stringValue } == ["me/app#42"])
        #expect(on["badge"]?["text"] == .string("2"), "the badge counts what was fetched")

        let none = try render(PrintedTree.input(event: state, state: ["hasSession": .bool(true)], workItems: []), gh, cache: temp.url)
        #expect(none["body"]?["message"] == .string("No issues match these filters. Clear them in the Filter menu."))
    }

    @Test func aSessionChangeRedrawsWithoutAskingGitHub() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        _ = try render(PrintedTree.input(workItems: []), FakeCommands([(["search", "issues"], .json(Self.searchJSON))]), cache: temp.url)
        // However old the list is.
        let lists = temp.url.appending(path: "lists.json")
        let text = try String(contentsOf: lists, encoding: .utf8)
        try Data(text.replacing(/"at":[0-9]+/, with: #""at":1"#).utf8).write(to: lists)

        let items = [Self.onIssue("h:s", "https://github.com/me/app/issues/42")]
        let changed: JSONValue = .object(["kind": .string("refresh"), "on": .array([.string("workItems")])])
        let gh = FakeCommands()
        let shown = try render(PrintedTree.input(event: changed, workItems: items), gh, cache: temp.url)
        #expect(PrintedTree.rows(shown).first.flatMap { PrintedTree.action($0, verb: "session.open") } != nil)
        let gone = try render(PrintedTree.input(event: changed, workItems: []), gh, cache: temp.url)
        #expect(PrintedTree.rows(gone).first.flatMap { PrintedTree.action($0, verb: "session.create") } != nil)
        #expect(gh.calls.isEmpty)

        // Any other refresh asks, and so does a session change with no list to redraw.
        for event in [JSONValue.object(["kind": .string("refresh")]), .object(["kind": .string("refresh"), "on": .array([.string("git"), .string("workItems")])])] {
            let timer = FakeCommands([(["search", "issues"], .json(Self.searchJSON))])
            _ = try render(PrintedTree.input(event: event, workItems: items), timer, cache: temp.url)
            #expect(timer.calls.count { $0.first == "search" } == 1)
        }
        let bare = FakeCommands([(["search", "issues"], .json(Self.searchJSON))])
        _ = try render(PrintedTree.input(event: changed, workItems: items), bare)
        #expect(bare.calls.count { $0.first == "search" } == 1)
    }

    @Test func startSessionNamesTheIssueWhateverThePromptSays() throws {
        let tree = try render(PrintedTree.input(props: ["prompt": .string("Do it")]), FakeCommands([(["search", "issues"], .json(Self.searchJSON))]))
        let row = try #require(PrintedTree.rows(tree).first)
        let start = try #require(PrintedTree.action(row, verb: "session.create"))
        #expect(start["prompt"] == .string("Do it") && start["issue"] == .string("https://github.com/me/app/issues/42"))
    }

    @Test func thePromptPropsFillTheirPlaceholders() async throws {
        let gh = FakeCommands([(["search", "issues"], .json(Self.searchJSON))])
        let tree = try render(PrintedTree.input(props: [
            "prompt": .string("/ptr:issue {n}"), "askPrompt": .string("Explain {repo}#{n} ({title}) at {url}; {unknown} stays"),
        ]), gh)
        let row = try #require(PrintedTree.rows(tree).first)
        #expect(PrintedTree.action(row, verb: "session.create")?["prompt"] == .string("/ptr:issue 42"))
        #expect(PrintedTree.action(row, verb: "agent.prompt")?["text"]
            == .string("Explain me/app#42 (Login fails on iPad) at https://github.com/me/app/issues/42; {unknown} stays"))
    }

    // MARK: - States

    @Test func missingGhShowsHowToInstallIt() async throws {
        let tree = try render(PrintedTree.input(), FakeCommands(fallback: .missing))
        #expect(try PrintedTree.problems(tree).isEmpty)
        #expect(tree["body"]?["kind"] == .string("empty"))
        #expect(tree["body"]?["action"]?["action"]?["verb"] == .string("open.url"))
        #expect(tree["body"]?["action"]?["action"]?["url"]?.stringValue?.hasPrefix("https://cli.github.com") == true)
    }

    @Test func signedOutGhOffersToSignIn() async throws {
        let tree = try render(PrintedTree.input(), FakeCommands(fallback: .signedOut))
        #expect(try PrintedTree.problems(tree).isEmpty)
        #expect(tree["body"]?["kind"] == .string("empty"))
        let action = try #require(tree["body"]?["action"]?["action"])
        #expect(action["verb"] == .string("terminal.run") && action["command"] == .string("gh auth login"))
    }

    @Test func aFailingOrGarbledGhIsAnErrorWithRetry() async throws {
        for result in [GhAnswer.failed("HTTP 502: Bad Gateway"), .json("<html>"), .json(#"{"not":"a list"}"#)] {
            let tree = try render(PrintedTree.input(), FakeCommands(fallback: result))
            #expect(try PrintedTree.problems(tree).isEmpty)
            #expect(tree["body"]?["kind"] == .string("error"))
            #expect(tree["body"]?["retry"] == .bool(true))
        }
        let failed = try render(PrintedTree.input(), FakeCommands(fallback: .failed("HTTP 502: Bad Gateway")))
        #expect(failed["body"]?["message"]?.stringValue?.contains("HTTP 502") == true)
        // The toolbar stays, so another source can be picked.
        #expect(PrintedTree.toolbar(failed, "source") != nil)
    }

    @Test func ghFailuresReadAsSignInOrTheirLastLine() throws {
        let hint = FakeCommands(fallback: .failed("To get started with GitHub CLI, please run:  gh auth login"))
        #expect(try render(PrintedTree.input(), hint)["body"]?["title"] == .string("Sign In to GitHub"))
        let lines = try render(PrintedTree.input(), FakeCommands(fallback: .failed("warning: slow\nHTTP 502\n")))
        #expect(lines["body"]?["message"] == .string("HTTP 502"))
        let silent = try render(PrintedTree.input(), FakeCommands(fallback: .failed("")))
        #expect(silent["body"]?["message"] == .string("gh exited with status 1"))
        let long = try render(PrintedTree.input(), FakeCommands(fallback: .failed(String(repeating: "x", count: 5000))))
        #expect(long["body"]?["message"]?.stringValue?.count == 300)
    }

    @Test func noIssuesIsAnEmptyListWithTheToolbar() async throws {
        let tree = try render(PrintedTree.input(), FakeCommands([(["search", "issues"], .json("[]"))]))
        #expect(try PrintedTree.problems(tree).isEmpty)
        #expect(tree["body"]?["kind"] == .string("empty"))
        #expect(tree["badge"] == nil)
        #expect(PrintedTree.toolbar(tree, "query") != nil)
        // The filter sits at the trailing edge (#1494).
        let kinds = tree["toolbar"]?.arrayValue?.compactMap { $0["kind"]?.stringValue }
        #expect(kinds == ["picker", "spacer", "menu", "search"])
    }

    @Test func badStdinStillPrintsTheDefaultView() async throws {
        let gh = FakeCommands([(["search", "issues"], .json("[]"))])
        let tree = try render(Data("garbage".utf8), gh)
        #expect(try PrintedTree.problems(tree).isEmpty)
        #expect(gh.calls.first?.starts(with: ["search", "issues", "--assignee", "@me"]) == true)
    }

    // MARK: - Detail

    @Test func aDetailEventFillsThatRowsDetail() async throws {
        let gh = FakeCommands([
            (["search", "issues"], .json(Self.searchJSON)),
            (["issue", "view"], .json(Self.viewJSON)),
        ])
        let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#42")])
        let tree = try render(PrintedTree.input(event: event), gh)
        #expect(try PrintedTree.problems(tree).isEmpty)
        #expect(gh.calls.contains(["issue", "view", "42", "-R", "github.com/me/app", "--json", Self.viewFields]))
        let row = try #require(PrintedTree.rows(tree).first { $0["id"] == .string("me/app#42") })
        let detail = try #require(row["detail"])
        #expect(detail["kind"] == .string("detail"))
        #expect(detail["text"] == .string("Tapping Sign In does nothing."))
        #expect(detail["markdown"] == .bool(true))
        let labels = detail["fields"]?.arrayValue?.compactMap { $0["label"]?.stringValue } ?? []
        #expect(labels.contains("Assignees") && labels.contains("Milestone"))
        #expect(detail["actions"]?.arrayValue?.isEmpty == false)
        // Only the asked row got one.
        #expect(PrintedTree.rows(tree).filter { $0["detail"] != nil }.count == 1)
    }

    @Test func aDetailOfAnUnknownOrHostileRowFetchesNothing() async throws {
        for row in ["me/app#abc", "../x#1", "me/app", "me/app#1 --web"] {
            let gh = FakeCommands([(["search", "issues"], .json(Self.searchJSON))])
            let event: JSONValue = .object(["kind": .string("detail"), "row": .string(row)])
            let tree = try render(PrintedTree.input(event: event), gh)
            #expect(!gh.calls.contains { $0.starts(with: ["issue", "view"]) })
            #expect(try PrintedTree.problems(tree).isEmpty)
        }
    }

    @Test func aFailedDetailIsAnErrorDetailOnTheRow() async throws {
        let gh = FakeCommands([(["search", "issues"], .json(Self.searchJSON)), (["issue", "view"], .failed("not found"))])
        let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#42")])
        let tree = try render(PrintedTree.input(event: event), gh)
        let row = try #require(PrintedTree.rows(tree).first { $0["id"] == .string("me/app#42") })
        #expect(row["detail"]?["kind"] == .string("error"))
    }

    /// Setting an issue field leaves the issue's `updatedAt` as it was: a detail is kept only until its list is fetched again.
    @Test func aFetchedDetailIsKeptUntilTheNextRefresh() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let gh = FakeCommands([(["search", "issues"], .json(Self.searchJSON)), (["issue", "view"], .json(Self.viewJSON))])
        let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#42")])
        func first(_ event: JSONValue, _ gh: FakeCommands) throws -> JSONValue? {
            try PrintedTree.rows(render(PrintedTree.input(event: event), gh, cache: temp.url)).first
        }
        let offline = FakeCommands(fallback: .failed("no network"))
        let state: JSONValue = .object(["kind": .string("state")])
        let refresh: JSONValue = .object(["kind": .string("refresh")])
        _ = try first(event, gh)
        #expect(try first(state, offline)?["detail"]?["text"] == .string("Tapping Sign In does nothing."))
        #expect(offline.calls.isEmpty)
        // A refresh that failed keeps its list, and the details with it.
        #expect(try first(refresh, offline)?["detail"] != nil)

        let list = FakeCommands([(["search", "issues"], .json(Self.searchJSON))])
        let refreshed = try first(refresh, list)
        #expect(refreshed?["detail"] == nil && refreshed?["lazyDetail"] == .bool(true))
        #expect(try first(state, offline)?["detail"] == nil)
        // Loaded again, it is kept again.
        #expect(try first(event, gh)?["detail"] != nil)
        #expect(try first(state, offline)?["detail"] != nil)
    }

    /// A detail an earlier version kept has no comments: it loads again.
    @Test func aDetailKeptByAnEarlierVersionLoadsAgain() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let gh = FakeCommands([(["search", "issues"], .json(Self.searchJSON)), (["issue", "view"], .json(Self.viewJSON))])
        let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#42")])
        _ = try render(PrintedTree.input(event: event), gh, cache: temp.url)
        let file = temp.url.appending(path: "details.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        let kept = text.replacing(#/"version":\d+,/#, with: "")
        #expect(kept != text)
        try Data(kept.utf8).write(to: file)

        let refresh = FakeCommands([(["search", "issues"], .json(Self.searchJSON))])
        let again = try render(PrintedTree.input(event: .object(["kind": .string("state")])), refresh, cache: temp.url)
        #expect(PrintedTree.rows(again).first?["detail"] == nil)
        #expect(PrintedTree.rows(again).first?["lazyDetail"] == .bool(true))
    }

    @Test func selectingARowReusesTheListedIssuesInsteadOfSearchingAgain() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        _ = try render(PrintedTree.input(), FakeCommands([(["search", "issues"], .json(Self.searchJSON))]), cache: temp.url)
        let gh = FakeCommands([(["issue", "view"], .json(Self.viewJSON))], fallback: .failed("API rate limit exceeded"))
        let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#42")])
        let tree = try render(PrintedTree.input(event: event), gh, cache: temp.url)
        #expect(gh.calls.map { Array($0.prefix(2)) } == [["issue", "view"], ["api", "graphql"], ["api", "graphql"]])
        #expect(PrintedTree.rows(tree).count == 2)
        #expect(PrintedTree.rows(tree).first?["detail"]?["text"] == .string("Tapping Sign In does nothing."))
        // Another query's list is never reused for it.
        let other = FakeCommands([(["search", "issues"], .json("[]"))])
        _ = try render(PrintedTree.input(event: event, state: ["scope": .string("created")]), other, cache: temp.url)
        #expect(other.calls.contains { $0.starts(with: ["search", "issues", "--author"]) })
    }

    @Test func tabsSharingTheCacheKeepEachOthersDetails() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let views = FakeCommands([(["search", "issues"], .json(Self.searchJSON)), (["issue", "view"], .json(Self.viewJSON))])
        let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#42")])
        _ = try render(PrintedTree.input(event: event), views, cache: temp.url)
        // Another tab, another scope: none of those rows.
        _ = try render(PrintedTree.input(state: ["scope": .string("repo")], repo: Self.repo),
                         FakeCommands([(["label", "list"], .json("[]"))], repo: "[]"), cache: temp.url)
        let again = try render(PrintedTree.input(event: .object(["kind": .string("state")])),
                                 FakeCommands([(["search", "issues"], .json(Self.searchJSON))]), cache: temp.url)
        #expect(PrintedTree.rows(again).first?["detail"]?["text"] == .string("Tapping Sign In does nothing."))
    }

    @Test func cachedDetailsNeverPushATreePastTheOutputCap() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let issues = (1...60).map { n in
            #"{"number":\#(n),"title":"I\#(n)","url":"https://github.com/me/app/issues/\#(n)","repository":{"nameWithOwner":"me/app"},"state":"open","updatedAt":"2026-12-18T09:30:00Z"}"#
        }
        let list = "[\(issues.joined(separator: ","))]"
        let body = String(repeating: "log line ", count: 4000)
        let view = #"{"number":1,"title":"I","state":"OPEN","body":"\#(body)","updatedAt":"2026-12-18T09:30:00Z"}"#
        for n in 1...60 {
            let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#\(n)")])
            _ = try render(PrintedTree.input(event: event), FakeCommands([(["search", "issues"], .json(list)), (["issue", "view"], .json(view))]), cache: temp.url)
        }
        let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#60")])
        let tree = try render(PrintedTree.input(event: event), FakeCommands([(["search", "issues"], .json(list)), (["issue", "view"], .json(view))]), cache: temp.url)
        #expect(try JSONEncoder().encode(tree).count < 1_048_576 / 2)
        let rows = PrintedTree.rows(tree)
        // The asked row always gets its detail; the others that don't fit ask again.
        #expect(rows.first { $0["id"] == .string("me/app#60") }?["detail"] != nil)
        #expect(rows.contains { $0["lazyDetail"] == .bool(true) })
        #expect(rows.contains { $0["detail"] != nil && $0["id"] != .string("me/app#60") })
    }

    @Test func aCachedDetailCarriesTheShowingTabsPromptsNeverTheFetchingTabs() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#42")])
        let custom: [String: JSONValue] = ["prompt": .string("Fix {repo}#{n}"), "askPrompt": .string("Explain {n}")]
        _ = try render(PrintedTree.input(event: event, props: custom),
                       FakeCommands([(["search", "issues"], .json(Self.searchJSON)), (["issue", "view"], .json(Self.viewJSON))]), cache: temp.url)
        let other = try render(PrintedTree.input(event: .object(["kind": .string("state")])),
                               FakeCommands([(["search", "issues"], .json(Self.searchJSON))]), cache: temp.url)
        let detail = try #require(PrintedTree.rows(other).first?["detail"])
        #expect(detail["text"] == .string("Tapping Sign In does nothing."))
        #expect(PrintedTree.action(detail, verb: "session.create")?["prompt"]
            == .string("Work on #42: Login fails on iPad\nhttps://github.com/me/app/issues/42"))
        #expect(PrintedTree.action(detail, verb: "agent.prompt")?["text"]?.stringValue?.hasPrefix("Look at GitHub issue") == true)
    }

    @Test func aDetailThatFailedToLoadAsksAgainNextTime() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#42")])
        let garbled = try render(PrintedTree.input(event: event),
                                 FakeCommands([(["search", "issues"], .json(Self.searchJSON)), (["issue", "view"], .json("[1]"))]), cache: temp.url)
        #expect(PrintedTree.rows(garbled).first?["detail"]?["kind"] == .string("error"))
        let again = try render(PrintedTree.input(), FakeCommands([(["search", "issues"], .json(Self.searchJSON))]), cache: temp.url)
        #expect(PrintedTree.rows(again).first?["detail"] == nil)
        #expect(PrintedTree.rows(again).first?["lazyDetail"] == .bool(true))
    }

    @Test func aListThatFailedToRefreshIsNeverReusedBySelection() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        _ = try render(PrintedTree.input(), FakeCommands([(["search", "issues"], .json(Self.searchJSON))]), cache: temp.url)
        _ = try render(PrintedTree.input(event: .object(["kind": .string("refresh")])), FakeCommands(fallback: .signedOut), cache: temp.url)
        let gh = FakeCommands([(["issue", "view"], .json(Self.viewJSON))], fallback: .signedOut)
        let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#42")])
        let tree = try render(PrintedTree.input(event: event), gh, cache: temp.url)
        #expect(gh.calls.contains { $0.starts(with: ["search", "issues"]) })
        #expect(tree["body"]?["title"] == .string("Sign In to GitHub"))
    }

    @Test func aCorruptDetailCacheIsIgnored() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        try Data("{broken".utf8).write(to: temp.url.appending(path: "details.json"))
        let tree = try render(PrintedTree.input(), FakeCommands([(["search", "issues"], .json(Self.searchJSON))]), cache: temp.url)
        #expect(PrintedTree.rows(tree).count == 2)
    }
}
