import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The My issues panel's Project scope (#1650): the issues a saved GitHub Project view shows, in its sort order and groups.
@Suite(.timeLimit(.minutes(1))) struct MyIssuesProjectTests {
    static let graphql = ["api", "graphql", "--hostname", "github.com"]
    static let stateEvent: JSONValue = .object(["kind": .string("state")])

    static let viewsJSON = """
    {"data":{"viewer":{"projectsV2":{"nodes":[
      {"id":"P2","title":"Roadmap","closed":false,"views":{"nodes":[{"id":"V1","name":"Next","filter":"is:open stage:Doing,Ready"},{"id":"V2","name":"All","filter":null}]}},
      {"id":"P1","title":"Old","closed":true,"views":{"nodes":[{"id":"V0","name":"Gone","filter":""}]}}]}}}}
    """

    // MARK: Fields of the views under test: names no real project here uses.

    static let stage = #"{"id":"F_stage","name":"Stage","dataType":"SINGLE_SELECT","options":[{"id":"o1","name":"Ready"},{"id":"o2","name":"Doing"},{"id":"o3","name":"Blocked"}]}"#
    /// An issue field: the project lists no options for it.
    static let urgency = #"{"id":"F_urgency","name":"Urgency","dataType":"SINGLE_SELECT","options":[]}"#
    static func field(_ name: String, _ type: String) -> String { #"{"id":"F_\#(name)","name":"\#(name)","dataType":"\#(type)"}"# }

    static func stageValue(_ option: String, _ id: String, _ color: String) -> String {
        #"{"field":{"id":"F_stage"},"option":"\#(option)","optionId":"\#(id)","color":"\#(color)"}"#
    }
    static func urgencyValue(_ option: String, _ color: String) -> String {
        """
        {"field":{"id":"F_urgency"},"issueFieldValue":{"option":"\(option)","optionId":"\(option)","color":"\(color)",
          "field":{"options":[{"id":"High","name":"High"},{"id":"Medium","name":"Medium"},{"id":"Low","name":"Low"}]}}}
        """
    }

    static func issue(_ number: Int, repo: String = "me/app", state: String = "OPEN", content: String = "", values: [String] = []) -> String {
        """
        {"content":{"__typename":"Issue","number":\(number),"title":"I\(number)","url":"https://github.com/\(repo)/issues/\(number)","state":"\(state)",
          "createdAt":"2026-12-01T00:00:00Z","updatedAt":"2026-12-02T00:00:00Z","author":{"login":"sam"},"repository":{"nameWithOwner":"\(repo)"},
          "comments":{"totalCount":2},"labels":{"nodes":[{"name":"bug","color":"d73a4a"}]}\(content.isEmpty ? "" : "," + content)},
          "fieldValues":{"nodes":[{},\((values + ["{}"]).joined(separator: ","))]}}
        """
    }

    static func page(
        _ items: [String], sort: [(field: String, direction: String)] = [], group: String? = nil, column: String? = nil, fields: [String] = [],
        total: Int? = nil, next: String? = nil
    ) -> String {
        let sorts = sort.map { #"{"direction":"\#($0.direction)","field":\#($0.field)}"# }.joined(separator: ",")
        return """
        {"data":{"view":{"sortByFields":{"nodes":[\(sorts)]},"groupByFields":{"nodes":[\(group ?? "")]},"verticalGroupByFields":{"nodes":[\(column ?? "")]},"fields":{"nodes":[\(fields.joined(separator: ","))]}},
         "project":{"items":{"totalCount":\(total ?? items.count),"pageInfo":{"hasNextPage":\(next != nil),"endCursor":"\(next ?? "end")"},
         "nodes":[\(items.joined(separator: ","))]}}}}
        """
    }

    static func isItems(_ call: [String]) -> Bool { call.contains { $0.hasPrefix("project=") } }

    private func gh(_ page: String, views: String = viewsJSON) -> FakeCommands {
        FakeCommands([(Self.graphql + ["-f", "view=V1"], .json(page)), (Self.graphql + ["-f", "view=V2"], .json(page)), (Self.graphql, .json(views))])
    }

    private func render(
        _ gh: FakeCommands, view: String? = nil, event: JSONValue = .object(["kind": .string("open")]), state: [String: JSONValue] = [:],
        repo: String? = nil, workItems: [JSONValue]? = nil, cache: URL? = nil
    ) throws -> JSONValue {
        var values = state
        values["scope"] = .string("project")
        if let view { values["view"] = .string(view) }
        let tree = try MyIssuesPanelTests().render(PrintedTree.input(event: event, state: values, repo: repo, workItems: workItems), gh, cache: cache)
        #expect(try PrintedTree.problems(tree).isEmpty)
        return tree
    }

    private func ids(_ tree: JSONValue) -> [String] { PrintedTree.rows(tree).compactMap { $0["id"]?.stringValue } }
    private func sections(_ tree: JSONValue) -> [String] { tree["body"]?["sections"]?.arrayValue?.compactMap { $0["title"]?.stringValue } ?? [] }
    private func badges(_ row: JSONValue?) -> [String] { row?["badges"]?.arrayValue?.compactMap { $0["text"]?.stringValue } ?? [] }
    private func note(_ tree: JSONValue) -> String { tree["body"]?["header"]?.arrayValue?.first?["text"]?.stringValue ?? "" }

    // MARK: - Views

    @Test func theFirstViewIsShownUntilOneIsPickedAndItsFilterIsPassedAsWritten() throws {
        let first = gh(Self.page([Self.issue(1)]))
        let tree = try render(first)
        let picker = try #require(PrintedTree.toolbar(tree, "view"))
        #expect(picker["value"] == .string("V1"))
        // Closed projects are left out.
        #expect(picker["options"]?.arrayValue?.compactMap { $0["title"]?.stringValue } == ["Roadmap › Next", "Roadmap › All"])
        let call = try #require(first.calls.first(where: Self.isItems))
        #expect(call.contains("project=P2") && call.contains("filter=is:open stage:Doing,Ready"))
        #expect(sections(tree) == ["Roadmap › Next"])

        let second = gh(Self.page([Self.issue(1)]))
        #expect(PrintedTree.toolbar(try render(second, view: "V2"), "view")?["value"] == .string("V2"))
        #expect(second.calls.contains { $0.contains("view=V2") && $0.contains("filter=") })
    }

    /// The session's own project comes first: one linked to its repository, else one named after it, else GitHub's first.
    @Test func untilAViewIsPickedTheSessionsProjectIsShown() throws {
        func views(linked: String) -> String {
            """
            {"data":{"repository":{"projectsV2":{"nodes":[\(linked)]}},"viewer":{"projectsV2":{"nodes":[
              {"id":"P3","title":"Other","closed":false,"views":{"nodes":[{"id":"V1","name":"Next","filter":""}]}},
              {"id":"P2","title":"App","closed":false,"views":{"nodes":[{"id":"V2","name":"Next","filter":""}]}},
              {"id":"P1","title":"Plan","closed":false,"views":{"nodes":[{"id":"V3","name":"Next","filter":""}]}}]}}}}
            """
        }
        func shown(_ linked: String, repo: String?, view: String? = nil, cache: URL? = nil) throws -> JSONValue? {
            let page = GhAnswer.json(Self.page([Self.issue(1)]))
            let commands = FakeCommands(["V1", "V2", "V3"].map { (Self.graphql + ["-f", "view=\($0)"], page) } + [(Self.graphql, .json(views(linked: linked)))])
            return PrintedTree.toolbar(try render(commands, view: view, event: Self.stateEvent, repo: repo, cache: cache), "view")?["value"]
        }
        #expect(try shown(#"{"id":"P1"}"#, repo: "git@github.com:me/app.git") == .string("V3"))
        #expect(try shown("", repo: "git@github.com:me/app.git") == .string("V2"))
        #expect(try shown("", repo: "git@github.com:me/none.git") == .string("V1"))
        #expect(try shown("", repo: nil) == .string("V1"))
        #expect(try shown(#"{"id":"P1"}"#, repo: "git@github.com:me/app.git", view: "V1") == .string("V1"))
        // Tabs of other repositories share the cache, never the default.
        let temp = try TempDir()
        defer { temp.remove() }
        #expect(try shown("", repo: nil, cache: temp.url) == .string("V1"))
        #expect(try shown("", repo: "git@github.com:me/app.git", cache: temp.url) == .string("V2"))
    }

    @Test func theScopeHidesTheStateAndSortPickers() throws {
        let tree = try render(gh(Self.page([Self.issue(1)])), state: ["state": .string("closed"), "sort": .string("number")])
        #expect(tree["toolbar"]?.arrayValue?.compactMap { $0["id"]?.stringValue } == ["scope", "view", "label", "hasSession", "query"])
        #expect(PrintedTree.toolbar(tree, "scope")?["value"] == .string("project"))
        #expect(ids(tree) == ["me/app#1"])
    }

    @Test func noProjectsAndADeletedViewAreClearEmptyStates() throws {
        let none = try render(gh("{}", views: #"{"data":{"viewer":{"projectsV2":{"nodes":[]}}}}"#))
        #expect(none["body"]?["kind"] == .string("empty") && none["body"]?["title"] == .string("No Projects"))
        #expect(PrintedTree.toolbar(none, "scope") != nil && PrintedTree.toolbar(none, "view") == nil)

        // Deleted, and in a project since closed.
        for view in ["V9", "V0"] {
            let commands = gh("{}")
            let gone = try render(commands, view: view)
            #expect(gone["body"]?["kind"] == .string("empty") && gone["body"]?["title"] == .string("View Not Found"))
            // The picker still offers the others.
            let picker = try #require(PrintedTree.toolbar(gone, "view"))
            #expect(picker["value"] == .string(view))
            #expect(picker["options"]?.arrayValue?.compactMap { $0["value"]?.stringValue } == [view, "V1", "V2"])
            #expect(!commands.calls.contains(where: Self.isItems))
        }
    }

    // MARK: - Sort

    @Test func aNormalFieldSortsByItsOptionOrderThenTheNextFieldThenBoardOrder() throws {
        let items = [
            Self.issue(1, values: [Self.stageValue("Ready", "o1", "GREEN"), #"{"field":{"id":"F_Cost"},"number":10}"#]),
            Self.issue(2),
            Self.issue(3, values: [Self.stageValue("Blocked", "o3", "RED")]),
            Self.issue(4, values: [Self.stageValue("Ready", "o1", "GREEN"), #"{"field":{"id":"F_Cost"},"number":9}"#]),
            Self.issue(5, values: [Self.stageValue("Blocked", "o3", "RED")]),
        ]
        let cost = Self.field("Cost", "NUMBER")
        let down = try render(gh(Self.page(items, sort: [(Self.stage, "DESC"), (cost, "ASC")])))
        // No value goes last, whatever the direction.
        #expect(ids(down) == [3, 5, 4, 1, 2].map { "me/app#\($0)" })
        let up = try render(gh(Self.page(items, sort: [(Self.stage, "ASC"), (cost, "DESC")])))
        #expect(ids(up) == [1, 4, 3, 5, 2].map { "me/app#\($0)" })
        #expect(up["body"]?["header"] == nil)
    }

    @Test func anIssueFieldSortsByTheOptionOrderItsValuesCarry() throws {
        let items = [
            Self.issue(1, values: [Self.urgencyValue("Low", "GREEN")]), Self.issue(2, values: [Self.urgencyValue("High", "RED")]),
            Self.issue(3, values: [Self.urgencyValue("Medium", "YELLOW")]),
        ]
        let tree = try render(gh(Self.page(items, sort: [(Self.urgency, "ASC")], fields: [Self.urgency])))
        #expect(ids(tree) == [2, 3, 1].map { "me/app#\($0)" })
        #expect(badges(PrintedTree.rows(tree).first) == ["High", "bug"])
    }

    @Test(arguments: [
        ("TEXT", #"{"field":{"id":"F_X"},"text":"v10"}"#, #"{"field":{"id":"F_X"},"text":"v9"}"#),
        ("DATE", #"{"field":{"id":"F_X"},"date":"2026-12-10"}"#, #"{"field":{"id":"F_X"},"date":"2026-12-09"}"#),
        ("ITERATION", #"{"field":{"id":"F_X"},"title":"A","startDate":"2026-12-10"}"#, #"{"field":{"id":"F_X"},"title":"B","startDate":"2026-12-01"}"#),
        ("NUMBER", #"{"field":{"id":"F_X"},"issueFieldValue":{"number":10}}"#, #"{"field":{"id":"F_X"},"issueFieldValue":{"number":9.5}}"#),
        ("DATE", #"{"field":{"id":"F_X"},"issueFieldValue":{"date":"2026-12-10"}}"#, #"{"field":{"id":"F_X"},"issueFieldValue":{"date":"2026-12-09"}}"#),
        ("TEXT", #"{"field":{"id":"F_X"},"issueFieldValue":{"text":"b"}}"#, #"{"field":{"id":"F_X"},"issueFieldValue":{"text":"A"}}"#),
    ])
    func otherValuesSortNaturally(type: String, larger: String, smaller: String) throws {
        let items = [Self.issue(1, values: [larger]), Self.issue(2, values: [smaller]), Self.issue(3)]
        let tree = try render(gh(Self.page(items, sort: [(Self.field("X", type), "ASC")])))
        #expect(ids(tree) == [2, 1, 3].map { "me/app#\($0)" })
    }

    @Test(arguments: [
        ("TITLE", #""title":"Part 10""#, #""title":"Part 9""#),
        ("ASSIGNEES", #""assignees":{"nodes":[{"login":"sam"}]}"#, #""assignees":{"nodes":[{"login":"kim"}]}"#),
        ("MILESTONE", #""milestone":{"title":"27.10"}"#, #""milestone":{"title":"27.9"}"#),
        ("ISSUE_TYPE", #""issueType":{"name":"Task"}"#, #""issueType":{"name":"Bug"}"#),
        ("PARENT_ISSUE", #""parent":{"title":"Z"}"#, #""parent":{"title":"A"}"#),
        ("CREATED", #""createdAt":"2026-12-09T00:00:00Z""#, #""createdAt":"2026-11-09T00:00:00Z""#),
        ("UPDATED", #""updatedAt":"2026-12-09T00:00:00Z""#, #""updatedAt":"2026-11-09T00:00:00Z""#),
        ("CLOSED", #""closedAt":"2026-12-09T00:00:00Z""#, #""closedAt":"2026-11-09T00:00:00Z""#),
        ("REPOSITORY", #""repository":{"nameWithOwner":"me/b"}"#, #""repository":{"nameWithOwner":"me/a"}"#),
    ])
    func theIssuesOwnValuesSortToo(type: String, larger: String, smaller: String) throws {
        // A repeated key: the last one wins.
        let tree = try render(gh(Self.page([Self.issue(1, content: larger), Self.issue(2, content: smaller)], sort: [(Self.field("X", type), "ASC")])))
        #expect(ids(tree).map { $0.suffix(2) } == ["#2", "#1"])
    }

    @Test func anUnsupportedSortFieldKeepsBoardOrderAndSaysSo() throws {
        let items = [Self.issue(5, values: [Self.stageValue("Blocked", "o3", "RED")]), Self.issue(1, values: [Self.stageValue("Ready", "o1", "GREEN")])]
        let reviewers = Self.field("Reviewers", "REVIEWERS")
        let tree = try render(gh(Self.page(items, sort: [(reviewers, "ASC"), (Self.stage, "ASC")])))
        #expect(ids(tree) == ["me/app#5", "me/app#1"])
        #expect(note(tree).contains("Reviewers"))
        // After a supported field, only the rest is dropped.
        let second = try render(gh(Self.page(items, sort: [(Self.stage, "ASC"), (reviewers, "ASC")])))
        #expect(ids(second) == ["me/app#1", "me/app#5"])
        #expect(note(second).contains("Reviewers"))
        // An unsupported grouping says so too.
        let group = try render(gh(Self.page(items, group: Self.field("Progress", "SUB_ISSUES_PROGRESS"))))
        #expect(sections(group) == ["Roadmap › Next"] && note(group).contains("Progress"))
    }

    // MARK: - Groups

    @Test func aGroupedViewHasOneSectionPerValueInOptionOrderAndTheEmptyOneLast() throws {
        let items = [
            Self.issue(1), Self.issue(2, values: [Self.stageValue("Blocked", "o3", "RED")]), Self.issue(3, values: [Self.stageValue("Ready", "o1", "GREEN")]),
            Self.issue(4, values: [Self.stageValue("Blocked", "o3", "RED")]),
        ]
        let tree = try render(gh(Self.page(items, group: Self.stage)))
        #expect(sections(tree) == ["Ready", "Blocked", "No Stage"])
        #expect(ids(tree) == [3, 2, 4, 1].map { "me/app#\($0)" })
        // Sorted by the same field, the groups follow its direction.
        let down = try render(gh(Self.page(items, sort: [(Self.stage, "DESC")], group: Self.stage)))
        #expect(sections(down) == ["Blocked", "Ready", "No Stage"])
        // A time groups by its day, and the view's sort orders each day.
        let day = [
            Self.issue(1, content: #""createdAt":"2026-12-02T09:00:00Z""#, values: [Self.stageValue("Blocked", "o3", "RED")]),
            Self.issue(2, content: #""createdAt":"2026-12-02T10:00:00Z""#, values: [Self.stageValue("Ready", "o1", "GREEN")]), Self.issue(3),
        ]
        let dates = try render(gh(Self.page(day, sort: [(Self.stage, "ASC")], group: Self.field("Created", "CREATED"))))
        #expect(sections(dates) == ["2026-12-01", "2026-12-02"])
        #expect(ids(dates) == [3, 2, 1].map { "me/app#\($0)" })
    }

    @Test func aBoardViewGroupsByItsColumns() throws {
        let items = [Self.issue(1, values: [Self.stageValue("Blocked", "o3", "RED")]), Self.issue(2, values: [Self.stageValue("Ready", "o1", "GREEN")])]
        #expect(sections(try render(gh(Self.page(items, column: Self.stage)))) == ["Ready", "Blocked"])
        // Its own grouping (a board's swimlanes) comes first.
        #expect(sections(try render(gh(Self.page(items, group: Self.field("Repo", "REPOSITORY"), column: Self.stage)))) == ["me/app"])
    }

    // MARK: - Rows

    @Test func rowsShowTheVisibleSingleSelectFieldsWithTheirColoursThenLabels() throws {
        let values = [Self.urgencyValue("High", "RED"), Self.stageValue("Doing", "o2", "YELLOW"), #"{"field":{"id":"F_Cost"},"number":3}"#]
        let fields = [Self.field("Title", "TITLE"), Self.stage, Self.field("Cost", "NUMBER"), Self.urgency]
        let row = try #require(PrintedTree.rows(try render(gh(Self.page([Self.issue(1, values: values)], fields: fields)))).first)
        #expect(badges(row) == ["Doing", "High", "bug"])
        let tints = row["badges"]?.arrayValue?.compactMap { $0["tint"]?.stringValue } ?? []
        #expect(tints.count == 3 && Set(tints).count == 3)
        // A field the view hides shows no badge, and a colour GitHub adds later still shows the value.
        let hidden = try render(gh(Self.page([Self.issue(1, values: [Self.urgencyValue("High", "RED"), Self.stageValue("Doing", "o2", "TEAL")])], fields: [Self.stage])))
        #expect(badges(PrintedTree.rows(hidden).first) == ["Doing", "bug"])
        #expect(PrintedTree.rows(hidden).first?["badges"]?.arrayValue?.first?["tint"] == nil)
    }

    @Test func draftsPullRequestsAndHiddenItemsAreLeftOutAndEachIssueKeepsItsRepository() throws {
        let items = [
            #"{"content":{"__typename":"DraftIssue"},"fieldValues":{"nodes":[]}}"#, #"{"content":{"__typename":"PullRequest"},"fieldValues":{"nodes":[]}}"#,
            #"{"content":null,"fieldValues":{"nodes":[]}}"#, "null", Self.issue(1), Self.issue(1, repo: "you/tool", state: "CLOSED"),
        ]
        let tree = try render(gh(Self.page(items)))
        #expect(ids(tree) == ["me/app#1", "you/tool#1"])
        let start = PrintedTree.rows(tree).last.flatMap { PrintedTree.action($0, verb: "session.create") }
        #expect(start?["remote"] == .string("https://github.com/you/tool"))
        // The badge counts open issues.
        #expect(tree["badge"]?["text"] == .string("1"))
        let empty = try render(gh(Self.page(Array(items.prefix(3)))))
        #expect(empty["body"]?["kind"] == .string("empty") && empty["badge"] == nil)
        #expect(empty["body"]?["message"] == .string("This view shows no issues."))
    }

    @Test func aSelectedRowLoadsItsDetailFromTheListItCameFrom() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        _ = try render(gh(Self.page([Self.issue(42)])), cache: temp.url)
        let view = FakeCommands([(["issue", "view"], .json(MyIssuesPanelTests.viewJSON))], fallback: .failed("rate limited"))
        let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#42")])
        let tree = try render(view, event: event, cache: temp.url)
        #expect(view.calls.count == 1)
        #expect(PrintedTree.rows(tree).first?["detail"]?["text"] == .string("Tapping Sign In does nothing."))
        // Nothing cached: the list, then the issue.
        let fresh = FakeCommands([
            (["issue", "view"], .json(MyIssuesPanelTests.viewJSON)), (Self.graphql + ["-f", "view=V1"], .json(Self.page([Self.issue(42)]))),
            (Self.graphql, .json(Self.viewsJSON)),
        ])
        #expect(PrintedTree.rows(try render(fresh, event: event)).first?["detail"]?["kind"] == .string("detail"))
    }

    // MARK: - Filters

    @Test func filteringNeverFetchesHoweverOldTheList() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let second = Self.issue(2, content: #""labels":{"nodes":[{"name":"mac","color":"0e8a16"}]}"#)
        _ = try render(gh(Self.page([Self.issue(1), second], sort: [(Self.stage, "ASC")])), cache: temp.url)
        let lists = temp.url.appending(path: "lists.json")
        let text = try String(contentsOf: lists, encoding: .utf8)
        try Data(text.replacing(/"at":[0-9]+/, with: #""at":1"#).utf8).write(to: lists)

        let offline = FakeCommands(fallback: .failed("rate limited"))
        let typed = try render(offline, event: Self.stateEvent, state: ["query": .string("i2")], cache: temp.url)
        #expect(ids(typed) == ["me/app#2"] && typed["badge"]?["text"] == .string("2"))
        let label = try render(offline, event: Self.stateEvent, state: ["label": .string("mac")], cache: temp.url)
        #expect(ids(label) == ["me/app#2"])
        #expect(PrintedTree.toolbar(label, "label")?["options"]?.arrayValue?.compactMap { $0["value"]?.stringValue } == ["", "bug", "mac"])
        let none = try render(offline, event: Self.stateEvent, state: ["hasSession": .bool(true)], workItems: [], cache: temp.url)
        #expect(none["body"]?["message"] == .string("No issues match these filters."))
        #expect(offline.calls.isEmpty)

        // Another view and a refresh fetch.
        let other = gh(Self.page([Self.issue(3)]))
        #expect(ids(try render(other, view: "V2", event: Self.stateEvent, cache: temp.url)) == ["me/app#3"])
        let refresh = gh(Self.page([Self.issue(4)]))
        #expect(ids(try render(refresh, event: .object(["kind": .string("refresh")]), cache: temp.url)) == ["me/app#4"])
    }

    // MARK: - Paging

    private static func numbers(_ range: ClosedRange<Int>) -> [String] { range.map { issue($0) } }

    private func paged(total: Int, third: String?) -> FakeCommands {
        FakeCommands([
            (Self.graphql + ["-f", "after=C1"], .json(Self.page(Self.numbers(100...199), total: total, next: "C2"))),
            (Self.graphql + ["-f", "after=C2"], .json(Self.page(Self.numbers(200...299), total: total, next: third))),
            (Self.graphql + ["-f", "after=C3"], .failed("a fourth page")),
            (Self.graphql + ["-f", "view=V1"], .json(Self.page(Self.numbers(1...100), total: total, next: "C1"))),
            (Self.graphql, .json(Self.viewsJSON)),
        ])
    }

    @Test func pagesJoinWithoutRepeatingAnIssueAndTheCapSaysThereAreMore() throws {
        let all = paged(total: 299, third: nil)
        let whole = try render(all)
        // An issue that moved between pages (100) is listed once.
        #expect(PrintedTree.rows(whole).count == 299 && Set(ids(whole)).count == 299)
        #expect(all.calls.filter(Self.isItems).count == 3)
        #expect(whole["body"]?["header"] == nil && whole["badge"]?["text"] == .string("299"))

        let capped = paged(total: 384, third: "C3")
        let tree = try render(capped)
        #expect(capped.calls.filter(Self.isItems).count == 3)
        #expect(note(tree).contains("300") && note(tree).contains("384"))
        #expect(tree["badge"]?["text"] == .string("299+"))
    }

    @Test func aPageThatFailsIsAnErrorNeverAShortList() throws {
        let commands = FakeCommands([
            (Self.graphql + ["-f", "after=C1"], .failed("HTTP 502")),
            (Self.graphql + ["-f", "view=V1"], .json(Self.page(Self.numbers(1...100), total: 150, next: "C1"))),
            (Self.graphql, .json(Self.viewsJSON)),
        ])
        let tree = try render(commands)
        #expect(tree["body"]?["kind"] == .string("error") && tree["body"]?["message"] == .string("HTTP 502"))
        #expect(PrintedTree.toolbar(tree, "view") != nil)
    }

    // MARK: - States

    @Test func withoutThePermissionAButtonAsksForItAndOtherScopesStillWork() throws {
        let message = "gh: Your token has not been granted the required scopes to execute this query. The 'projectsV2' field requires one of the following scopes: ['read:project']"
        let commands = FakeCommands([(Self.graphql, .failed(message)), (["search", "issues"], .json(MyIssuesPanelTests.searchJSON))])
        let tree = try render(commands)
        #expect(tree["body"]?["kind"] == .string("empty"))
        let action = try #require(tree["body"]?["action"]?["action"])
        #expect(action["verb"] == .string("terminal.run") && action["command"] == .string("gh auth refresh -s read:project"))
        #expect(PrintedTree.toolbar(tree, "scope")?["options"]?.arrayValue?.count == 4)
        #expect(PrintedTree.rows(try MyIssuesPanelTests().render(PrintedTree.input(), commands)).count == 2)
    }

    @Test func missingSignedOutAndGarbledGhReadAsInTheOtherScopes() throws {
        #expect(try render(FakeCommands(fallback: .missing))["body"]?["title"] == .string("GitHub CLI Not Found"))
        #expect(try render(FakeCommands(fallback: .signedOut))["body"]?["title"] == .string("Sign In to GitHub"))
        for commands in [FakeCommands(fallback: .json("<html>")), FakeCommands(fallback: .json(#"{"data":null}"#)), gh(#"{"data":{"view":null,"project":null}}"#)] {
            #expect(try render(commands)["body"]?["kind"] == .string("error"))
        }
    }

    @Test func aHostileCachedListIsFetchedAgain() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        _ = try render(gh(Self.page([Self.issue(1)])), cache: temp.url)
        let lists = temp.url.appending(path: "lists.json")
        let text = try String(contentsOf: lists, encoding: .utf8)
        try Data(text.replacingOccurrences(of: #""project":{"#, with: #""project":7,"was":{"#).utf8).write(to: lists)
        let again = gh(Self.page([Self.issue(1)]))
        #expect(ids(try render(again, event: Self.stateEvent, cache: temp.url)) == ["me/app#1"])
        #expect(!again.calls.isEmpty)
    }

    @Test func anItemGitHubWithholdsLeavesTheRestListedAndSaysSo() throws {
        // Its title names the permission: only the error may say it is missing.
        let page = Self.page([#"{"content":null,"fieldValues":{"nodes":[]}}"#, Self.issue(1, content: #""title":"Ask for read:project""#)])
        let saml = "gh: Resource protected by organization SAML enforcement."
        let commands = FakeCommands([(Self.graphql + ["-f", "view=V1"], .partial(page, error: saml)), (Self.graphql, .json(Self.viewsJSON))])
        let tree = try render(commands)
        #expect(ids(tree) == ["me/app#1"])
        #expect(note(tree).contains("SAML"))
        // With nothing usable it is the error itself.
        let bare = FakeCommands([
            (Self.graphql + ["-f", "view=V1"], .partial(#"{"data":{"view":null,"project":null}}"#, error: "gh: Timeout")), (Self.graphql, .json(Self.viewsJSON)),
        ])
        #expect(try render(bare)["body"]?["message"] == .string("gh: Timeout"))
    }

    @Test func aMissingPermissionIsReadFromTheAnswersErrorsToo() throws {
        let answer = #"{"data":{"viewer":{"projectsV2":null}},"errors":[{"type":"INSUFFICIENT_SCOPES","message":"no"}]}"#
        let tree = try render(FakeCommands([(Self.graphql, .partial(answer, error: "gh: no"))]))
        #expect(tree["body"]?["action"]?["action"]?["command"] == .string("gh auth refresh -s read:project"))
    }

    @Test(arguments: [2_000, 8_000]) func longPromptsNeverPushTheListPastTheOutputLimit(length: Int) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let props: [String: JSONValue] = ["prompt": .string(String(repeating: "x", count: length))]
        let state: [String: JSONValue] = ["scope": .string("project")]
        let view = MyIssuesPanelTests.viewJSON.replacingOccurrences(of: "Tapping", with: String(repeating: "log ", count: 5000))
        let answers: [([String], GhAnswer)] = [
            (["issue", "view"], .json(view)), (Self.graphql + ["-f", "after=C1"], .json(Self.page(Self.numbers(101...200), next: "C2"))),
            (Self.graphql + ["-f", "after=C2"], .json(Self.page(Self.numbers(201...300)))),
            (Self.graphql + ["-f", "view=V1"], .json(Self.page(Self.numbers(1...100), next: "C1"))), (Self.graphql, .json(Self.viewsJSON)),
        ]
        var tree = JSONValue.null
        for number in 1...15 {
            let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#\(number)")])
            tree = try MyIssuesPanelTests().render(PrintedTree.input(event: event, state: state, props: props), FakeCommands(answers), cache: temp.url)
        }
        #expect(try JSONEncoder().encode(tree).count < PanelRunner.outputLimit)
        #expect(PrintedTree.rows(tree).first { $0["id"] == .string("me/app#15") }?["detail"] != nil)
        let count = PrintedTree.rows(tree).count
        #expect(length == 2_000 ? count == 300 : count < 300 && note(tree).contains("\(count)"))
    }
}
