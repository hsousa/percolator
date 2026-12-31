import Foundation
import PercolatorPanelsKit
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The My issues panel's nested sub-issues (#1662): in a Project view all of them, in This Repo the listed ones.
@Suite(.timeLimit(.minutes(1))) struct MyIssuesHierarchyTests {
    private typealias Project = MyIssuesProjectTests

    private static let refresh: JSONValue = .object(["kind": .string("refresh")])

    /// An issue with node id `N<number>`, its parent and how many of its sub-issues are done.
    private static func issue(
        _ number: Int, in parent: Int? = nil, of repo: String = "me/app", subs: (done: Int, total: Int) = (0, 0), state: String = "OPEN",
        title: String? = nil, repo own: String = "me/app", values: [String] = []
    ) -> String {
        var content = [#""id":"N\#(number)""#, #""subIssuesSummary":{"total":\#(subs.total),"completed":\#(subs.done)}"#]
        if let parent { content.append(#""parent":{"title":"I\#(parent)","number":\#(parent),"repository":{"nameWithOwner":"\#(repo)"}}"#) }
        if let title { content.append(#""title":"\#(title)""#) }
        return Project.issue(number, repo: own, state: state, content: content.joined(separator: ","), values: values)
    }

    private func project(
        _ items: [String], subIssues: [Int: [String]] = [:], sort: [(field: String, direction: String)] = [], group: String? = nil, fields: [String] = []
    ) throws -> FakeProject {
        var project = try Project.page(items, sort: sort, group: group, fields: fields)
        for (parent, children) in subIssues { project.subIssues["N\(parent)"] = try children.map(Project.item) }
        return project
    }

    private func render(
        _ gh: FakeCommands, _ state: [String: JSONValue] = [:], source: String = "view:V1", event: JSONValue = .object(["kind": .string("open")]),
        props: [String: JSONValue] = [:], workItems: [JSONValue]? = nil, cache: URL? = nil
    ) throws -> JSONValue {
        let input = PrintedTree.input(
            event: event, state: state.merging(["source": .string(source)]) { $1 }, props: props, repo: MyIssuesPanelTests.repo, workItems: workItems)
        let tree = try MyIssuesPanelTests().render(input, gh, cache: cache)
        #expect(try PrintedTree.problems(tree).isEmpty)
        return tree
    }

    /// Every row as `#1(#2 #3(#4))`: `#` and its number, its children in brackets.
    private func outline(_ tree: JSONValue) -> String { PrintedTree.rows(tree).map(shape).joined(separator: " ") }
    private func shape(_ row: JSONValue) -> String {
        let name = "#" + (row["id"]?.stringValue?.split(separator: "#").last.map(String.init) ?? "?")
        guard let children = row["children"]?.arrayValue else { return name }
        return "\(name)(\(children.map(shape).joined(separator: " ")))"
    }
    private func all(_ rows: [JSONValue]) -> [JSONValue] { rows.flatMap { [$0] + all($0["children"]?.arrayValue ?? []) } }
    private func row(_ tree: JSONValue, _ number: Int) -> JSONValue? {
        all(PrintedTree.rows(tree)).first { $0["id"]?.stringValue?.hasSuffix("#\(number)") == true }
    }
    private func texts(_ row: JSONValue?) -> [String] {
        (row?["accessories"]?.arrayValue ?? []).filter { $0["kind"] == .string("text") }.compactMap { $0["value"]?.stringValue }
    }
    private func note(_ tree: JSONValue) -> String { tree["body"]?["header"]?.arrayValue?.first?["text"]?.stringValue ?? "" }
    private func subIssueCalls(_ gh: FakeCommands) -> Int { gh.calls.count { FakeProject.name($0) == "subIssues" } }

    // MARK: - Nesting

    @Test func subIssuesOfSeveralLevelsNestFoldedWithTheirProgress() throws {
        let items = [Self.issue(3, in: 2), Self.issue(1, subs: (3, 5)), Self.issue(2, in: 1, subs: (0, 1)), Self.issue(4)]
        var fake = try project(items)
        // Five, but GitHub gives two: the rest are ones the person can't see.
        fake.subIssues["N1"] = try [Self.issue(2, in: 1, subs: (0, 1)), Self.issue(5, in: 1, state: "CLOSED")].map(Project.item)
        let tree = try render(FakeCommands(project: fake))
        #expect(outline(tree) == "#1(#2(#3) #5) #4")
        #expect(row(tree, 1)?["collapsed"] == .bool(true) && row(tree, 2)?["collapsed"] == .bool(true) && row(tree, 4)?["collapsed"] == nil)
        #expect(texts(row(tree, 1)) == ["3 of 5"] && texts(row(tree, 2)) == ["0 of 1"] && texts(row(tree, 4)).isEmpty)
        // Nested rows act like any other.
        #expect(row(tree, 3)?["lazyDetail"] == .bool(true) && row(tree, 3)?["actions"]?.arrayValue?.count == 4)
        #expect(row(tree, 3)?["subtitle"] == .string("#3 · sam"))
    }

    @Test func missingSubIssuesAreLoadedLevelByLevelOnlyWhereSomeAreMissing() throws {
        let items = [Self.issue(1, subs: (1, 2)), Self.issue(7, subs: (0, 1)), Self.issue(8, in: 7)]
        let gh = FakeCommands(project: try project(items, subIssues: [
            1: [Self.issue(2, in: 1, subs: (1, 1), state: "CLOSED"), Self.issue(3, in: 1)], 2: [Self.issue(4, in: 2, repo: "you/tool")],
        ]))
        let tree = try render(gh)
        #expect(outline(tree) == "#1(#2(#4) #3) #7(#8)")
        #expect(row(tree, 4)?["id"] == .string("you/tool#4"))
        #expect(subIssueCalls(gh) == 2)
        #expect(!gh.calls.contains { FakeProject.value("p0", in: $0) == "N7" || FakeProject.value("p1", in: $0) == "N7" })
        // The badge counts the view's open issues only.
        #expect(tree["badge"]?["text"] == .string("3"))
        // Nothing missing: nothing asked.
        let whole = FakeCommands(project: try project([Self.issue(7, subs: (0, 1)), Self.issue(8, in: 7)]))
        #expect(outline(try render(whole)) == "#7(#8)" && subIssueCalls(whole) == 0)
    }

    /// The view leaves out a closed parent between two issues it lists.
    @Test func aListedIssueNestsUnderALoadedParentAndIsListedOnce() throws {
        let gh = FakeCommands(project: try project([Self.issue(3, in: 2), Self.issue(1, subs: (1, 1))], subIssues: [
            1: [Self.issue(2, in: 1, subs: (0, 1), state: "CLOSED")], 2: [Self.issue(3, in: 2)],
        ]))
        let tree = try render(gh)
        #expect(outline(tree) == "#1(#2(#3))" && tree["badge"]?["text"] == .string("2"))
    }

    @Test func anIssueWhoseParentIsNotListedNamesIt() throws {
        let tree = try render(FakeCommands(project: project([Self.issue(2, in: 1), Self.issue(3, in: 9, of: "you/tool")])))
        #expect(outline(tree) == "#2 #3")
        #expect(row(tree, 2)?["subtitle"] == .string("#2 · sam · in #1"))
        #expect(row(tree, 3)?["subtitle"] == .string("#3 · sam · in you/tool#9"))
        // Listed, a parent in another repository holds its child, and one with the same number elsewhere doesn't.
        let other = try render(FakeCommands(project: project([
            Self.issue(3, in: 9, of: "you/tool"), Self.issue(9), Self.issue(9, subs: (0, 1), repo: "you/tool"),
        ])))
        #expect(outline(other) == "#9 #9(#3)" && PrintedTree.rows(other).last?["id"] == .string("you/tool#9"))
    }

    @Test func aLoopInTheDataKeepsEveryIssueOnce() throws {
        let items = [Self.issue(1, in: 2, subs: (0, 1)), Self.issue(2, in: 1, subs: (0, 1)), Self.issue(3, in: 3, subs: (0, 1)), Self.issue(4, in: 1)]
        let tree = try render(FakeCommands(project: project(items)))
        let ids = all(PrintedTree.rows(tree)).compactMap { $0["id"]?.stringValue }
        #expect(ids.count == 4 && Set(ids).count == 4)
    }

    @Test func issuesDeeperThanAPanelNestsStayAtItsLastLevel() throws {
        let items = (1...10).map { Self.issue($0, in: $0 == 1 ? nil : $0 - 1, subs: $0 == 10 ? (0, 0) : (0, 1)) }
        #expect(outline(try render(FakeCommands(project: project(items)))) == "#1(#2(#3(#4(#5(#6(#7(#8 #9 #10)))))))")
    }

    // MARK: - Order and groups

    @Test func eachLevelKeepsTheViewsOrderAndAParentPicksTheGroup() throws {
        let ready = [Project.stageValue("Ready", "o1", "GREEN")], doing = [Project.stageValue("Doing", "o2", "YELLOW")]
        let blocked = [Project.stageValue("Blocked", "o3", "RED")]
        let items = [
            Self.issue(1, subs: (0, 4), values: doing), Self.issue(2, in: 1, values: blocked), Self.issue(3, in: 1, values: ready), Self.issue(4, values: ready),
        ]
        // Outside the view, 5 is in the project and 6 isn't.
        let loaded = [Self.issue(6, in: 1), Self.issue(5, in: 1, values: doing)]
        let project = try project(items, subIssues: [1: loaded], sort: [(Project.stage, "ASC")], group: Project.stage, fields: [Project.stage])
        let tree = try render(FakeCommands(project: project))
        #expect(tree["body"]?["sections"]?.arrayValue?.compactMap { $0["title"]?.stringValue } == ["Ready", "Doing"])
        #expect(outline(tree) == "#4 #1(#3 #5 #2 #6)")
        #expect(row(tree, 5)?["badges"]?.arrayValue?.first?["text"] == .string("Doing"))
        // Grouped by one field and sorted by another, children follow the sort alone.
        let titled = [
            Self.issue(1, subs: (0, 2), values: doing), Self.issue(2, in: 1, title: "B", values: ready), Self.issue(3, in: 1, title: "A", values: blocked),
        ]
        let byTitle = try self.project(titled, sort: [(Project.field("Title", "TITLE"), "ASC")], group: Project.stage)
        #expect(outline(try render(FakeCommands(project: byTitle))) == "#1(#3 #2)")
    }

    // MARK: - Filters

    @Test func filtersKeepAMatchWithItsParentsOpenAndLeaveTheRestOut() throws {
        let items = [
            Self.issue(1, subs: (0, 2), title: "Panels"), Self.issue(2, in: 1, subs: (0, 1), title: "Lists"), Self.issue(3, in: 2, title: "Table"),
            Self.issue(4, in: 1, title: "Board"), Self.issue(5, title: "Other"),
        ]
        let gh = FakeCommands(project: try project(items))
        let table = try render(gh, ["query": .string("table")])
        #expect(outline(table) == "#1(#2(#3))")
        #expect(row(table, 1)?["collapsed"] == .bool(false) && row(table, 2)?["collapsed"] == .bool(false))
        #expect(table["badge"]?["text"] == .string("5"))
        // A parent that matches comes without the children that don't.
        #expect(outline(try render(gh, ["query": .string("panels")])) == "#1")
        #expect(try render(gh, ["query": .string("nothing")])["body"]?["kind"] == .string("empty"))
        let session: JSONValue = .object(["url": .string("https://github.com/me/app/issues/4"), "session": .string("studio:s1")])
        let working = try render(gh, ["hasSession": .bool(true)], workItems: [session])
        #expect(outline(working) == "#1(#4)")
        let nested = try #require(row(working, 4))
        #expect(PrintedTree.action(nested, verb: "session.open")?["session"] == .string("studio:s1"))
    }

    // MARK: - Setting

    @Test func theToggleIsOnByDefaultAndNeverCountsAsAFilter() throws {
        let gh = FakeCommands(project: try project([Self.issue(1, subs: (0, 2)), Self.issue(2, in: 1)], subIssues: [1: [Self.issue(3, in: 1)]]))
        let toggle = try #require(PrintedTree.toolbar(try render(gh), "hierarchy"))
        #expect(toggle["kind"] == .string("toggle") && toggle["title"] == .string("Show Hierarchy") && toggle["value"] == .bool(true) && toggle["default"] == nil)
        let flat = FakeCommands(project: try project([Self.issue(1, subs: (0, 2)), Self.issue(2, in: 1)]))
        let tree = try render(flat, ["hierarchy": .bool(false)])
        #expect(outline(tree) == "#1 #2" && subIssueCalls(flat) == 0)
        #expect(texts(row(tree, 1)).isEmpty && row(tree, 2)?["subtitle"] == .string("#2 · sam"))
        #expect(PrintedTree.toolbar(tree, "hierarchy")?["value"] == .bool(false))
        // The lists of a search have no parents to nest by.
        let search = FakeCommands([(["search", "issues"], .json(MyIssuesPanelTests.searchJSON))])
        #expect(PrintedTree.toolbar(try render(search, source: "assigned"), "hierarchy") == nil)
    }

    @Test func turningItOffReusesTheListAndTurningItOnShowsItWhileTheRestLoads() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let state: JSONValue = .object(["kind": .string("state")])
        let project = try project([Self.issue(1, subs: (0, 2)), Self.issue(2, in: 1)], subIssues: [1: [Self.issue(2, in: 1), Self.issue(3, in: 1)]])
        let off: [String: JSONValue] = ["hierarchy": .bool(false)]
        _ = try render(FakeCommands(project: project), off, cache: temp.url)
        // Loaded flat: shown at once, and refreshed right after.
        let offline = FakeCommands(fallback: .failed("offline"))
        let first = try render(offline, event: state, cache: temp.url)
        #expect(first["stale"] == .bool(true) && offline.calls.isEmpty && PrintedTree.rows(first).count == 2)
        #expect(outline(try render(FakeCommands(project: project), event: Self.refresh, cache: temp.url)) == "#1(#2 #3)")
        // Loaded whole: off and on again fetch nothing, and off hides what the view doesn't list.
        let flat = try render(offline, off, event: state, cache: temp.url)
        #expect(outline(flat) == "#1 #2" && flat["stale"] == nil)
        #expect(outline(try render(offline, event: state, cache: temp.url)) == "#1(#2 #3)" && offline.calls.isEmpty)
    }

    // MARK: - Failures and limits

    @Test func aFailureKeepsTheListAndSaysSo() throws {
        var project = try project([Self.issue(1, subs: (0, 2)), Self.issue(2, in: 1)], subIssues: [1: [Self.issue(2, in: 1), Self.issue(3, in: 1)]])
        project.failures["subIssues"] = .failed("HTTP 502")
        let tree = try render(FakeCommands(project: project))
        #expect(outline(tree) == "#1(#2)" && note(tree).contains("HTTP 502"))
        for garbled in ["<html>", #"{"data":{"p0":7}}"#, #"{"data":{"p0":{"subIssues":{"nodes":[null,{"id":3},7]}}}}"#] {
            project.failures["subIssues"] = .json(garbled)
            #expect(outline(try render(FakeCommands(project: project))) == "#1(#2)")
        }
        // An answer in part is used, and what GitHub said is shown.
        project.failures = [:]
        project.withheld = "gh: Resource protected by organization SAML enforcement."
        let partial = try render(FakeCommands(project: project))
        #expect(outline(partial) == "#1(#2 #3)" && note(partial).contains("SAML"))
    }

    @Test func aRefreshThatLosesTheSubIssuesKeepsTheListThatHasThem() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        var project = try project([Self.issue(1, subs: (0, 1))], subIssues: [1: [Self.issue(2, in: 1)]])
        _ = try render(FakeCommands(project: project), cache: temp.url)
        project.failures["subIssues"] = .failed("HTTP 502")
        let kept = try render(FakeCommands(project: project), event: Self.refresh, cache: temp.url)
        #expect(outline(kept) == "#1(#2)" && note(kept).contains("Couldn't refresh this list: HTTP 502"))
        // The person's own Reload shows what there is, and a list already short is still brought up to date.
        #expect(outline(try render(FakeCommands(project: project), event: .object(["kind": .string("reload")]), cache: temp.url)) == "#1")
        project.items.append(try Project.item(Self.issue(3)))
        #expect(outline(try render(FakeCommands(project: project), event: Self.refresh, cache: temp.url)) == "#1 #3")
    }

    /// Two tabs share the cache: the one without the hierarchy never takes the other's sub-issues away.
    @Test func aFlatTabLeavesTheOthersListWhole() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let project = try project([Self.issue(1, subs: (0, 1))], subIssues: [1: [Self.issue(42, in: 1)]])
        _ = try render(FakeCommands(project: project), cache: temp.url)
        _ = try render(FakeCommands(project: project), ["hierarchy": .bool(false)], event: Self.refresh, cache: temp.url)
        let gh = FakeCommands([(["issue", "view"], .json(MyIssuesPanelTests.viewJSON))], fallback: .failed("offline"))
        let tree = try render(gh, event: .object(["kind": .string("detail"), "row": .string("me/app#42")]), cache: temp.url)
        #expect(row(tree, 42)?["detail"]?["text"] == .string("Tapping Sign In does nothing."))
    }

    /// Sub-issues the person can't see never come: they use up no room, and the parents after them are still asked about.
    @Test func hiddenSubIssuesNeverStandForLoadedOnes() throws {
        let hidden = (1...10).map { Self.issue($0, subs: (0, 100)) }
        let gh = FakeCommands(project: try project(hidden + [Self.issue(11, subs: (0, 1))], subIssues: [11: [Self.issue(12, in: 11)]]))
        let tree = try render(gh)
        #expect(outline(tree).hasSuffix("#10 #11(#12)") && tree["body"]?["header"] == nil)
        // At most a few calls at once, each parent asked about once.
        #expect(subIssueCalls(gh) == 11)
    }

    @Test func atMostThreeHundredSubIssuesAreLoaded() throws {
        let items = (1...5).map { Self.issue($0, subs: (0, 90)) }
        let children = Dictionary(uniqueKeysWithValues: (1...5).map { parent in
            (parent, (1...90).map { Self.issue(parent * 1000 + $0, in: parent) })
        })
        let gh = FakeCommands(project: try project(items, subIssues: children))
        let tree = try render(gh)
        #expect(all(PrintedTree.rows(tree)).count == 305 && note(tree).contains("300"))
        // A call that never answers must not take the list with it.
        #expect(gh.requests.filter { FakeProject.name(Array($0.arguments.dropFirst())) == "subIssues" }.allSatisfy { $0.timeout != nil })
    }

    @Test func longPromptsLeaveOutLoadedSubIssuesBeforeListedOnes() throws {
        let items = [Self.issue(1, subs: (0, 100))] + (2...100).map { Self.issue($0) }
        let project = try project(items, subIssues: [1: (1...100).map { Self.issue(1000 + $0, in: 1) }])
        let tree = try render(FakeCommands(project: project), props: ["prompt": .string(String(repeating: "x", count: 6000))])
        #expect(try JSONEncoder().encode(tree).count < PanelRunner.outputLimit)
        #expect(PrintedTree.rows(tree).count == 100)
        let nested = row(tree, 1)?["children"]?.arrayValue?.count ?? 0
        #expect(nested > 0 && nested < 100 && note(tree).contains("\(100 - nested) sub-issues"))
    }

    // MARK: - Details and This Repo

    @Test func aNestedRowLoadsItsDetail() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let project = try project([Self.issue(1, subs: (0, 1))], subIssues: [1: [Self.issue(42, in: 1)]])
        _ = try render(FakeCommands(project: project), cache: temp.url)
        let gh = FakeCommands([(["issue", "view"], .json(MyIssuesPanelTests.viewJSON))], fallback: .failed("rate limited"))
        let tree = try render(gh, event: .object(["kind": .string("detail"), "row": .string("me/app#42")]), cache: temp.url)
        #expect(row(tree, 42)?["detail"]?["text"] == .string("Tapping Sign In does nothing.") && row(tree, 1)?["detail"] == nil)
    }

    @Test func thisRepoNestsTheIssuesItLists() throws {
        func listed(_ number: Int, in parent: Int? = nil, total: Int = 0) -> String {
            let above = parent.map { #","parent":{"number":\#($0),"repository":{"nameWithOwner":"me/app"}}"# } ?? ""
            return """
            {"number":\(number),"title":"I\(number)","state":"OPEN","updatedAt":"2026-12-0\(number)T00:00:00Z","createdAt":"2026-12-01T00:00:00Z",
             "url":"https://github.com/me/app/issues/\(number)","author":{"login":"sam"},"repository":{"nameWithOwner":"me/app"},
             "comments":{"totalCount":2},"subIssuesSummary":{"total":\(total),"completed":1}\(above)}
            """
        }
        let issues = [listed(1, total: 3), listed(2, in: 1), listed(3, in: 1), listed(4, in: 9)].joined(separator: ",")
        let gh = FakeCommands([(["label", "list"], .json("[]"))], repo: "[\(issues)]")
        let tree = try render(gh, source: "repo")
        #expect(outline(tree) == "#4 #1(#3 #2)" && subIssueCalls(gh) == 0)
        #expect(texts(row(tree, 1)) == ["1 of 3"] && row(tree, 4)?["subtitle"] == .string("#4 · sam · in #9"))
        #expect(row(tree, 2)?["accessories"]?.arrayValue?.contains { $0["kind"] == .string("count") && $0["value"] == .number(2) } == true)
        #expect(tree["badge"]?["text"] == .string("4") && PrintedTree.toolbar(tree, "hierarchy") != nil)
        let flat = try render(gh, ["hierarchy": .bool(false)], source: "repo")
        #expect(outline(flat) == "#4 #3 #2 #1")
        // GitHub applies the label: the parents without it still come, and don't count.
        let bug = listed(2, in: 1).replacingOccurrences(of: #""number":2"#, with: #""labels":[{"name":"bug","color":"d73a4a"}],"number":2"#)
        let labelled = FakeCommands([(["label", "list"], .json("[]"))], repo: "[\([listed(1, total: 3), bug, listed(3, in: 1)].joined(separator: ","))]")
        let bugs = try render(labelled, ["label": .string("bug")], source: "repo")
        #expect(outline(bugs) == "#1(#2)" && row(bugs, 1)?["collapsed"] == .bool(false) && bugs["badge"]?["text"] == .string("1"))
        #expect(outline(try render(labelled, ["label": .string("bug"), "hierarchy": .bool(false)], source: "repo")) == "#2")
    }

    /// A parent in an organization that wants another sign-in: GitHub answers in part.
    @Test func thisRepoShowsWhatAnAnswerInPartHolds() throws {
        let nodes = #"{"number":1,"title":"I1","url":"https://github.com/me/app/issues/1","state":"OPEN","repository":{"nameWithOwner":"me/app"},"parent":null}"#
        let gh = FakeCommands([
            (["label", "list"], .json("[]")),
            (Project.graphql, .partial(#"{"data":{"repository":{"issues":{"nodes":[\#(nodes)]}}}}"#, error: "gh: SAML enforcement")),
        ])
        let tree = try render(gh, source: "repo")
        #expect(outline(tree) == "#1" && note(tree).contains("SAML"))
    }

    @Test func thisRepoReadsMissingSignedOutAndFailingGhAsBefore() throws {
        #expect(try render(FakeCommands(fallback: .missing), source: "repo")["body"]?["title"] == .string("GitHub CLI Not Found"))
        #expect(try render(FakeCommands(fallback: .signedOut), source: "repo")["body"]?["title"] == .string("Sign In to GitHub"))
        #expect(try render(FakeCommands(fallback: .failed("HTTP 502")), source: "repo")["body"]?["message"] == .string("HTTP 502"))
        #expect(try render(FakeCommands(fallback: .json("<html>")), source: "repo")["body"]?["kind"] == .string("error"))
    }
}
