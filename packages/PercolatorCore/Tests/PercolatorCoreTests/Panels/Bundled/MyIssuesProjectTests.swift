import Foundation
import PercolatorProtocol
import Synchronization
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
          "comments":{"totalCount":2},"labels":{"nodes":[{"name":"bug","color":"d73a4a"}]}},"override":{\(content)},
          "fieldValues":{"nodes":[{},\((values + ["{}"]).joined(separator: ","))]}}
        """
    }

    /// A project whose every view sorts, groups and shows as given.
    static func page(
        _ items: [String], sort: [(field: String, direction: String)] = [], group: String? = nil, column: String? = nil, fields: [String] = [],
        views: String = viewsJSON
    ) throws -> FakeProject {
        let sorts = sort.map { #"{"direction":"\#($0.direction)","field":\#($0.field)}"# }.joined(separator: ",")
        let config = """
        {"sortByFields":{"nodes":[\(sorts)]},"groupByFields":{"nodes":[\(group ?? "")]},"verticalGroupByFields":{"nodes":[\(column ?? "")]},
         "fields":{"nodes":[\(fields.joined(separator: ","))]}}
        """
        return FakeProject(views: try json(views), config: try json(config), items: try items.map(item))
    }

    /// `issue(…)`'s text, its `content` in place of what every issue has.
    static func item(_ text: String) throws -> JSONValue {
        guard case .object(var item) = try json(text), case .object(var content)? = item["content"] else { return try json(text) }
        if case .object(let override)? = item.removeValue(forKey: "override") { content.merge(override) { $1 } }
        item["content"] = .object(content)
        return .object(item)
    }

    static func json(_ text: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }

    static func isItems(_ call: [String]) -> Bool { call.contains { $0.hasPrefix("project=") } }

    /// The GraphQL calls made, by `FakeProject.name`.
    private func asked(_ gh: FakeCommands) -> [String] { gh.calls.compactMap(FakeProject.name) }

    private func gh(_ project: FakeProject) -> FakeCommands { FakeCommands(project: project) }

    private static let refresh: JSONValue = .object(["kind": .string("refresh")])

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
        let first = gh(try Self.page([Self.issue(1)]))
        let tree = try render(first)
        let picker = try #require(PrintedTree.toolbar(tree, "source"))
        #expect(picker["value"] == .string("view:V1"))
        // Closed projects are left out.
        #expect(PrintedTree.sources(tree) == ["assigned", "created", "mentioned", "view:V1", "view:V2"])
        let call = try #require(first.calls.first(where: Self.isItems))
        #expect(call.contains("project=P2") && call.contains("filter=is:open stage:Doing,Ready"))
        // Not grouped: a header would only repeat the source menu.
        #expect(sections(tree).isEmpty && tree["body"]?["sections"]?.arrayValue?.count == 1)

        let second = gh(try Self.page([Self.issue(1)]))
        #expect(PrintedTree.toolbar(try render(second, view: "V2"), "source")?["value"] == .string("view:V2"))
        #expect(second.calls.contains { $0.contains("view=V2") })
        #expect(second.calls.contains { Self.isItems($0) && $0.contains("filter=") })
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
            let commands = gh(try Self.page([Self.issue(1)], views: views(linked: linked)))
            return PrintedTree.toolbar(try render(commands, view: view, event: Self.stateEvent, repo: repo, cache: cache), "source")?["value"]
        }
        #expect(try shown(#"{"id":"P1"}"#, repo: "git@github.com:me/app.git") == .string("view:V3"))
        #expect(try shown("", repo: "git@github.com:me/app.git") == .string("view:V2"))
        #expect(try shown("", repo: "git@github.com:me/none.git") == .string("view:V1"))
        #expect(try shown("", repo: nil) == .string("view:V1"))
        #expect(try shown(#"{"id":"P1"}"#, repo: "git@github.com:me/app.git", view: "V1") == .string("view:V1"))
        // Tabs of other repositories share the cache, never the default.
        let temp = try TempDir()
        defer { temp.remove() }
        #expect(try shown("", repo: nil, cache: temp.url) == .string("view:V1"))
        #expect(try shown("", repo: "git@github.com:me/app.git", cache: temp.url) == .string("view:V2"))
    }

    @Test func theScopeHidesTheStateAndSortPickers() throws {
        let tree = try render(gh(Self.page([Self.issue(1)])), state: ["state": .string("closed"), "sort": .string("number")])
        #expect(tree["toolbar"]?.arrayValue?.compactMap { $0["id"]?.stringValue } == ["source", "filters", "query"])
        #expect(PrintedTree.toolbar(tree, "filters")?["items"]?.arrayValue?.compactMap { $0["id"]?.stringValue } == ["label", "hasSession", "hierarchy"])
        #expect(ids(tree) == ["me/app#1"])
    }

    @Test func noProjectsAndADeletedViewAreClearEmptyStates() throws {
        let none = try render(gh(Self.page([], views: #"{"data":{"viewer":{"projectsV2":{"nodes":[]}}}}"#)))
        #expect(none["body"]?["kind"] == .string("empty") && none["body"]?["title"] == .string("No Projects"))
        #expect(PrintedTree.toolbar(none, "source")?["value"] == .string("projects") && PrintedTree.sources(none).last == "projects")

        // Deleted, and in a project since closed.
        for view in ["V9", "V0"] {
            var project = try Self.page([])
            project.config = .null
            let commands = gh(project)
            let gone = try render(commands, view: view)
            #expect(gone["body"]?["kind"] == .string("empty") && gone["body"]?["title"] == .string("View Not Found"))
            // The picker still offers the others.
            #expect(PrintedTree.toolbar(gone, "source")?["value"] == .string("view:\(view)"))
            #expect(PrintedTree.sources(gone).suffix(3) == ["view:V1", "view:V2", "view:\(view)"])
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
        #expect(sections(group).isEmpty && note(group).contains("Progress"))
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
        #expect(view.calls.count == 3 && !view.calls.contains(where: Self.isItems))
        #expect(PrintedTree.rows(tree).first?["detail"]?["text"] == .string("Tapping Sign In does nothing."))
        // Nothing cached: the list, then the issue.
        let fresh = FakeCommands([(["issue", "view"], .json(MyIssuesPanelTests.viewJSON))], project: try Self.page([Self.issue(42)]))
        #expect(PrintedTree.rows(try render(fresh, event: event)).first?["detail"]?["kind"] == .string("detail"))
    }

    /// The view's visible single-select fields join the detail by name; one the issue has itself is listed once. They are
    /// the row's, never kept with the detail another scope shows.
    @Test func aDetailListsTheViewsFieldsByName() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let row = Self.issue(42, values: [Self.stageValue("Doing", "o2", "YELLOW"), Self.urgencyValue("High", "RED")])
        let issue = FakeIssue(status: "In progress", values: #"[{"option":"High","field":{"name":"Urgency"}}]"#)
        let answers: [(prefix: [String], answer: GhAnswer)] = [
            (["issue", "view"], .json(MyIssuesPanelTests.viewJSON)), (["search", "issues"], .json(MyIssuesPanelTests.searchJSON)),
        ]
        let commands = FakeCommands(answers, project: try Self.page([row], fields: [Self.stage, Self.urgency]), issue: issue)
        let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#42")])
        func fields(_ tree: JSONValue) -> [String] {
            (PrintedTree.rows(tree).first?["detail"]?["fields"]?.arrayValue ?? []).prefix(4)
                .map { "\($0["label"]?.stringValue ?? "")=\($0["value"]?.stringValue ?? "")" }
        }
        let tree = try render(commands, event: event, cache: temp.url)
        #expect(fields(tree) == ["State=In progress", "Stage=Doing", "Urgency=High", "Author=sam"])
        #expect(badges(PrintedTree.rows(tree).first) == ["Doing", "High", "bug"])
        // Kept, it reads the same here; in another scope it has the issue's own fields only.
        #expect(fields(try render(commands, event: Self.stateEvent, cache: temp.url)) == ["State=In progress", "Stage=Doing", "Urgency=High", "Author=sam"])
        let view = try MyIssuesPanelTests().render(
            PrintedTree.input(event: event, state: ["scope": .string("assigned")]), commands, cache: temp.url)
        #expect(try PrintedTree.problems(view).isEmpty)
        let assigned = try MyIssuesPanelTests().render(PrintedTree.input(event: Self.stateEvent), FakeCommands(answers), cache: temp.url)
        #expect(fields(assigned) == ["State=In progress", "Urgency=High", "Author=sam", "Assignees=me"])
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
        #expect(none["body"]?["message"] == .string("No issues match these filters. Clear them in the Filter menu."))
        #expect(offline.calls.isEmpty)

        // Another view and a refresh fetch.
        let other = gh(try Self.page([Self.issue(3)]))
        #expect(ids(try render(other, view: "V2", event: Self.stateEvent, cache: temp.url)) == ["me/app#3"])
        let refresh = gh(try Self.page([Self.issue(4)]))
        #expect(ids(try render(refresh, event: .object(["kind": .string("refresh")]), cache: temp.url)) == ["me/app#4"])
    }

    // MARK: - Paging

    private static func numbers(_ range: ClosedRange<Int>) -> [String] { range.map { issue($0) } }

    private func paged(_ count: Int) throws -> FakeProject { try Self.page(Self.numbers(1...count), fields: [Self.stage]) }

    /// A round trip is what takes time: both ends are read at once, an issue and its values too, and only a third hundred waits.
    @Test(arguments: [
        (1, []), (100, []), (101, []), (200, []), (201, ["C100"]), (300, ["C100"]),
    ]) func bothEndsAreReadAtOnceAndThenOnlyTheMiddle(count: Int, after: [String]) throws {
        let gh = gh(try paged(count))
        let tree = try render(gh)
        #expect(ids(tree) == (1...count).map { "me/app#\($0)" })
        #expect(tree["body"]?["header"] == nil && tree["badge"]?["text"] == .string("\(count)"))
        let pages = (["first", "last"] + after).flatMap { ["\($0).content", "\($0).values"] }
        #expect(asked(gh) == ["views", "config"] + pages)
    }

    @Test func theCapKeepsTheFirstIssuesAndSaysThereAreMore() throws {
        let gh = gh(try paged(384))
        let tree = try render(gh)
        #expect(ids(tree) == (1...300).map { "me/app#\($0)" })
        #expect(note(tree).contains("300") && note(tree).contains("384"))
        #expect(tree["badge"]?["text"] == .string("300+"))
        #expect(!asked(gh).contains { $0.hasPrefix("C300") })
    }

    /// Nothing matching in a view cut at the limit says what was searched (#1692); a view that fits says only that nothing matches.
    @Test(arguments: [(384, " Only the first 300 of this view's 384 items were searched."), (300, "")])
    func anEmptyResultSaysWhenTheViewWasCut(count: Int, note: String) throws {
        let tree = try render(gh(try paged(count)), state: ["query": .string("1079")])
        #expect(tree["body"]?["message"] == .string("No issues match this text." + note))
    }

    @Test func anIssueOnTwoPagesIsListedOnce() throws {
        var project = try paged(299)
        project.items[150] = try Self.item(Self.issue(20))
        let tree = try render(gh(project))
        #expect(PrintedTree.rows(tree).count == 298 && Set(ids(tree)).count == 298)
    }

    /// The two ends disagree on how many items there are: the list changed between them, so they may not join.
    @Test func endsThatDontJoinAreReadInOrderInstead() throws {
        var project = try paged(150)
        project.totals = ["last": 149]
        let gh = gh(project)
        #expect(ids(try render(gh)) == (1...150).map { "me/app#\($0)" })
        #expect(asked(gh).suffix(2) == ["C100.content", "C100.values"])
    }

    @Test(arguments: ["first.content", "first.values", "last.content", "last.values", "C100.content", "C100.values"])
    func aPageThatFailsIsAnErrorNeverAShortList(page: String) throws {
        var project = try paged(250)
        project.failures = [page: .failed("HTTP 502")]
        let tree = try render(gh(project))
        #expect(tree["body"]?["kind"] == .string("error") && tree["body"]?["message"] == .string("HTTP 502"))
        #expect(PrintedTree.toolbar(tree, "source")?["value"] == .string("view:V1"))
    }

    /// An issue closed between the calls for the issues and for their fields shifts one of the two.
    @Test func anIssueWithoutItsFieldsIsReadAgain() throws {
        var project = try Self.page([Self.issue(1, values: [Self.stageValue("Ready", "o1", "GREEN")])], group: Self.stage)
        let once = Mutex(true)
        project.dropsValues = { once.withLock { drops in defer { drops = false }; return drops } }
        let settled = try render(gh(project))
        #expect(sections(settled) == ["Ready"] && settled["body"]?["header"] == nil)
        // Still changing: the list says that fields may be missing.
        project.dropsValues = { true }
        #expect(note(try render(gh(project))).contains("changed while"))
    }

    @Test func onlyWhatTheViewUsesIsAskedFor() throws {
        func query(_ project: FakeProject, _ part: String) throws -> String? {
            let gh = gh(project)
            _ = try render(gh, state: ["hierarchy": .bool(false)])
            return gh.calls.first { FakeProject.name($0) == part }.flatMap { FakeProject.value("query", in: $0) }
        }
        let item = [Self.issue(1)]
        // Shown but not sorted by: no order of its options is needed.
        let badges = try Self.page(item, fields: [Self.urgency, Self.field("Milestone", "MILESTONE")])
        let content = try #require(try query(badges, "first.content"))
        #expect(!FakeProject.extras.contains { content.contains($0) })
        #expect(try query(badges, "first.values")?.contains("options") == false)
        #expect(try query(Self.page(item, sort: [(Self.urgency, "ASC")]), "first.values")?.contains("options") == true)
        #expect(try query(Self.page(item, sort: [(Self.stage, "ASC")]), "first.values")?.contains("options") == false)
        #expect(try query(Self.page(item, group: Self.field("Milestone", "MILESTONE")), "first.content")?.contains("milestone") == true)
        // No field of the items' own: their values aren't read.
        #expect(try query(Self.page(item, sort: [(Self.field("Title", "TITLE"), "ASC")]), "first.values") == nil)
    }

    // MARK: - The view as it was

    @Test func theNextRunAsksForTheItemsWithTheViews() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        for (count, ends) in [(80, ["first"]), (150, ["first", "last"]), (384, ["first"])] {
            let project = try paged(count)
            _ = try render(gh(project), event: Self.refresh, cache: temp.url)
            let again = gh(project)
            let tree = try render(again, event: Self.refresh, cache: temp.url)
            #expect(ids(tree) == (1...min(count, 300)).map { "me/app#\($0)" })
            // One call for the views, its fields included, and no end that isn't shown.
            #expect(asked(again).prefix(1 + ends.count * 2) == (["views"] + ends.flatMap { ["\($0).content", "\($0).values"] })[...])
            #expect(!asked(again).contains("config"))
        }
    }

    @Test func aListThatGrewIsReadToItsEnd() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        _ = try render(gh(paged(90)), event: Self.refresh, cache: temp.url)
        #expect(ids(try render(gh(paged(230)), event: Self.refresh, cache: temp.url)).count == 230)
        _ = try render(gh(paged(384)), event: Self.refresh, cache: temp.url)
        let shrunk = try render(gh(paged(150)), event: Self.refresh, cache: temp.url)
        #expect(ids(shrunk).count == 150 && shrunk["body"]?["header"] == nil)
    }

    @Test func aViewEditedSinceIsAskedForAgain() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let items = [Self.issue(1, values: [Self.stageValue("Blocked", "o3", "RED")]), Self.issue(2, values: [Self.stageValue("Ready", "o1", "GREEN")])]
        _ = try render(gh(Self.page(items)), event: Self.refresh, cache: temp.url)
        // Its sort: the items' values weren't asked for last time.
        #expect(ids(try render(gh(Self.page(items, sort: [(Self.stage, "ASC")])), event: Self.refresh, cache: temp.url)) == ["me/app#2", "me/app#1"])
        // Its filter: the items asked for with the old one are dropped.
        let views = Self.viewsJSON.replacingOccurrences(of: "is:open stage:Doing,Ready", with: "is:closed")
        let filtered = gh(try Self.page(items, sort: [(Self.stage, "ASC")], views: views))
        _ = try render(filtered, event: Self.refresh, cache: temp.url)
        #expect(filtered.calls.last(where: Self.isItems)?.contains("filter=is:closed") == true)
        // Deleted: said, whatever the early answers hold.
        var gone = try Self.page(items, views: views.replacingOccurrences(of: "V1", with: "V7"))
        gone.config = .null
        _ = try render(gh(Self.page(items)), view: "V1", event: Self.refresh, cache: temp.url)
        #expect(try render(gh(gone), view: "V1", event: Self.refresh, cache: temp.url)["body"]?["title"] == .string("View Not Found"))
    }

    @Test(arguments: [
        #""plan":7"#, #""plan":{"id":"V1","project":3,"filter":"","config":{}}"#, #""plan":{"id":"V1","project":"P2","filter":"","config":[]}"#,
        #""plan":{"id":"V1","project":"P2","filter":"is:open stage:Doing,Ready","config":{"sortByFields":{"nodes":[null,{"field":7}]},"fields":3},"total":"x"}"#,
    ]) func aHostileOrOlderPlanIsIgnored(plan: String) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        _ = try render(gh(Self.page([Self.issue(1)])), cache: temp.url)
        let lists = temp.url.appending(path: "lists.json")
        let text = try String(contentsOf: lists, encoding: .utf8)
        #expect(text.contains(#""plan":{"#))
        try Data(text.replacingOccurrences(of: #""plan":{"#, with: plan + #","was":{"#).utf8).write(to: lists)
        #expect(ids(try render(gh(Self.page([Self.issue(2)])), event: Self.refresh, cache: temp.url)) == ["me/app#2"])
    }

    // MARK: - The last list first

    @Test func openingShowsTheLastListAsStaleWithoutAskingAndARefreshFetches() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        #expect(try render(gh(Self.page([Self.issue(1)])), cache: temp.url)["stale"] == nil)
        let offline = FakeCommands(fallback: .failed("offline"))
        let opened = try render(offline, cache: temp.url)
        #expect(ids(opened) == ["me/app#1"] && opened["stale"] == .bool(true) && offline.calls.isEmpty)
        let refreshed = try render(gh(Self.page([Self.issue(2)])), event: Self.refresh, cache: temp.url)
        #expect(ids(refreshed) == ["me/app#2"] && refreshed["stale"] == nil)
    }

    @Test func aRefreshThatFailsKeepsTheListAndSaysWhy() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        _ = try render(gh(Self.page([Self.issue(1)])), cache: temp.url)
        for _ in 1...2 {
            let tree = try render(FakeCommands(fallback: .failed("HTTP 502")), event: Self.refresh, cache: temp.url)
            #expect(ids(tree) == ["me/app#1"] && note(tree).contains("HTTP 502") && tree["stale"] == nil)
        }
        // What only the person can fix takes the list's place.
        #expect(try render(FakeCommands(fallback: .signedOut), event: Self.refresh, cache: temp.url)["body"]?["title"] == .string("Sign In to GitHub"))
    }

    // MARK: - States

    @Test func withoutThePermissionAButtonAsksForItAndOtherScopesStillWork() throws {
        let message = "gh: Your token has not been granted the required scopes to execute this query. The 'projectsV2' field requires one of the following scopes: ['read:project']"
        let commands = FakeCommands([(Self.graphql, .failed(message)), (["search", "issues"], .json(MyIssuesPanelTests.searchJSON))])
        let tree = try render(commands)
        #expect(tree["body"]?["kind"] == .string("empty"))
        let action = try #require(tree["body"]?["action"]?["action"])
        #expect(action["verb"] == .string("terminal.run") && action["command"] == .string("gh auth refresh -s read:project"))
        #expect(PrintedTree.sources(tree) == ["assigned", "created", "mentioned", "projects"])
        #expect(PrintedTree.rows(try MyIssuesPanelTests().render(PrintedTree.input(), commands)).count == 2)
    }

    @Test func missingSignedOutAndGarbledGhReadAsInTheOtherScopes() throws {
        #expect(try render(FakeCommands(fallback: .missing))["body"]?["title"] == .string("GitHub CLI Not Found"))
        #expect(try render(FakeCommands(fallback: .signedOut))["body"]?["title"] == .string("Sign In to GitHub"))
        var gone = try Self.page([])
        gone.config = .null
        for commands in [FakeCommands(fallback: .json("<html>")), FakeCommands(fallback: .json(#"{"data":null}"#)), gh(gone)] {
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
        let again = gh(try Self.page([Self.issue(1)]))
        #expect(ids(try render(again, event: Self.stateEvent, cache: temp.url)) == ["me/app#1"])
        #expect(!again.calls.isEmpty)
    }

    @Test func anItemGitHubWithholdsLeavesTheRestListedAndSaysSo() throws {
        // Its title names the permission: only the error may say it is missing.
        var project = try Self.page([#"{"content":null,"fieldValues":{"nodes":[]}}"#, Self.issue(1, content: #""title":"Ask for read:project""#)])
        project.withheld = "gh: Resource protected by organization SAML enforcement."
        let commands = gh(project)
        let tree = try render(commands)
        #expect(ids(tree) == ["me/app#1"])
        #expect(note(tree).contains("SAML"))
        // With nothing usable it is the error itself.
        project.failures = ["first": .partial(#"{"data":{"project":null}}"#, error: "gh: Timeout")]
        let bare = gh(project)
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
        let project = try paged(300)
        let issue = FakeIssue(comments: Array(repeating: FakeIssue.comment(String(repeating: "\u{1F41B}", count: 5000)), count: 40))
        var tree = JSONValue.null
        for number in 1...15 {
            let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#\(number)")])
            tree = try MyIssuesPanelTests().render(PrintedTree.input(event: event, state: state, props: props), FakeCommands([(["issue", "view"], .json(view))], project: project, issue: issue), cache: temp.url)
        }
        #expect(try JSONEncoder().encode(tree).count < PanelRunner.outputLimit)
        #expect(PrintedTree.rows(tree).first { $0["id"] == .string("me/app#15") }?["detail"] != nil)
        let count = PrintedTree.rows(tree).count
        #expect(length == 2_000 ? count == 300 : count < 300 && note(tree).contains("\(count)"))
    }
}
