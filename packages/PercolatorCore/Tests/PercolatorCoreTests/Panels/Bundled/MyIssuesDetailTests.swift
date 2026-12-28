import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// What the My issues panel's detail says beyond the issue's body (#1661): its status, issue fields and comments.
@Suite(.timeLimit(.minutes(1))) struct MyIssuesDetailTests {
    private static let event: JSONValue = .object(["kind": .string("detail"), "row": .string("me/app#42")])
    private static let body = "Tapping Sign In does nothing."

    private func commands(_ issue: FakeIssue = FakeIssue(), view: String = MyIssuesPanelTests.viewJSON) -> FakeCommands {
        FakeCommands([
            (["search", "issues"], .json(MyIssuesPanelTests.searchJSON)), (["issue", "list"], .json("[\(MyIssuesPanelTests.viewJSON)]")),
            (["issue", "view"], .json(view)),
        ], issue: issue)
    }

    private func detail(_ gh: FakeCommands, scope: String = "assigned", cache: URL? = nil) throws -> JSONValue {
        let input = PrintedTree.input(event: Self.event, state: ["scope": .string(scope)], repo: MyIssuesPanelTests.repo)
        let tree = try MyIssuesPanelTests().render(input, gh, cache: cache)
        #expect(try PrintedTree.problems(tree).isEmpty)
        return try #require(PrintedTree.rows(tree).first { $0["id"] == .string("me/app#42") }?["detail"])
    }

    /// The detail's one section, of comments; nil when it has none.
    private func comments(_ issue: FakeIssue, view: String = MyIssuesPanelTests.viewJSON) throws -> JSONValue? {
        let detail = try detail(commands(issue, view: view))
        #expect(detail["sections"]?.arrayValue?.count ?? 1 == 1)
        return detail["sections"]?.arrayValue?.first
    }

    private func texts(_ section: JSONValue?) -> [String] { section?["entries"]?.arrayValue?.compactMap { $0["text"]?.stringValue } ?? [] }

    private func fields(_ detail: JSONValue) -> [String] {
        (detail["fields"]?.arrayValue ?? []).map { "\($0["label"]?.stringValue ?? "")=\($0["value"]?.stringValue ?? "")" }
    }

    // MARK: - Status and fields

    @Test(arguments: ["assigned", "created", "mentioned", "repo"]) func theStatusAndIssueFieldsAreListedByName(scope: String) throws {
        let issue = FakeIssue(status: "In progress", values: """
        [{},{"option":"Urgent","field":{"name":"Priority"}},{"number":3,"field":{"name":"Effort"}},{"date":"2026-12-31","field":{"name":"Due"}},
         {"text":"Ana","field":{"name":"Reviewer"}},{"options":[{"name":"Mac"},{"name":"iOS"}],"field":{"name":"Platforms"}},
         {"text":"","field":{"name":"Blank"}},{"text":"nameless","field":null}]
        """)
        let gh = commands(issue)
        let detail = try detail(gh, scope: scope)
        #expect(fields(detail).prefix(7) == [
            "State=In progress", "Priority=Urgent", "Effort=3", "Due=2026-12-31", "Reviewer=Ana", "Platforms=Mac, iOS", "Author=sam",
        ])
        #expect(detail["fields"]?.arrayValue?.first?["role"] == .string("success"))
        let asked = try #require(gh.calls.first(where: FakeIssue.isIssue))
        #expect(FakeProject.value("owner", in: asked) == "me" && FakeProject.value("name", in: asked) == "app")
        #expect(FakeProject.value("query", in: asked)?.contains("issue(number: 42)") == true)
    }

    @Test(arguments: [("OPEN", "Open"), ("CLOSED", "Closed")]) func withoutAStatusOrFieldsItSaysOpenOrClosed(state: String, shown: String) throws {
        let view = MyIssuesPanelTests.viewJSON.replacingOccurrences(of: "OPEN", with: state)
        #expect(fields(try detail(commands(view: view))).prefix(2) == ["State=\(shown)", "Author=sam"])
    }

    @Test func theListNeverAsksForAnyOfIt() throws {
        let gh = commands()
        _ = try MyIssuesPanelTests().render(PrintedTree.input(), gh)
        #expect(!gh.calls.contains(where: FakeIssue.isIssue))
    }

    // MARK: - Comments

    @Test func noCommentsNoSection() throws {
        let detail = try detail(commands())
        #expect(detail["text"] == .string(Self.body) && detail["sections"] == nil)
    }

    @Test func commentsAreASectionOldestFirstWithAuthorAndDate() throws {
        let section = try comments(FakeIssue(comments: [
            FakeIssue.comment("Same here.\n\n- iPad", at: "2026-12-05T12:00:00Z"), FakeIssue.comment("Fixed.", by: nil, at: "2026-12-06T12:00:00Z"),
        ]))
        let expected = #"""
        {"id":"comments","title":"Comments","entries":[
          {"id":"C1","title":"kim","date":"2026-12-05T12:00:00Z","text":"Same here.\n\n- iPad","markdown":true},
          {"id":"C2","title":"ghost","date":"2026-12-06T12:00:00Z","text":"Fixed.","markdown":true}]}
        """#
        #expect(try section == JSONDecoder().decode(JSONValue.self, from: Data(expected.utf8)))
    }

    @Test func aLongThreadShowsItsLatestAndSaysHowManyAreLeftOut() throws {
        let section = try comments(FakeIssue(comments: (1...42).map { FakeIssue.comment("Comment \($0).") }))
        #expect(section?["note"] == .string("12 earlier comments aren't shown."))
        #expect(texts(section) == (13...42).map { "Comment \($0)." })
        let one = try comments(FakeIssue(comments: (1...31).map { FakeIssue.comment("Comment \($0).") }))
        #expect(one?["note"] == .string("1 earlier comment isn't shown."))
    }

    @Test func aLongCommentIsCutAndSaysSo() throws {
        let section = try comments(FakeIssue(comments: [FakeIssue.comment(String(repeating: "x", count: 5000)), FakeIssue.comment("Short.")]))
        #expect(texts(section) == [String(repeating: "x", count: 4000) + "…", "Short."])
        #expect(section?["entries"]?.arrayValue?.map { $0["badges"]?.arrayValue?.first?["text"] } == [.string("Shortened"), nil])
    }

    /// Hidden on GitHub, as spam or off-topic: its place and why, never its text.
    @Test func aHiddenCommentSaysWhyWithoutItsText() throws {
        let section = try comments(FakeIssue(comments: [
            FakeIssue.comment("Buy now.", hiddenAs: "spam"), FakeIssue.comment("Same as #7.", hiddenAs: "OFF_TOPIC"),
            FakeIssue.comment("Gone.", hiddenAs: ""), FakeIssue.comment("Real."),
        ]))
        #expect(texts(section) == ["Real."])
        let badges = section?["entries"]?.arrayValue?.map { $0["badges"]?.arrayValue?.first?["text"]?.stringValue }
        #expect(badges == ["Hidden as spam", "Hidden as off-topic", "Hidden", nil])
        #expect(section?["note"] == nil)
    }

    /// Long text in a wide script, body included, stays within the detail's bytes: the latest comments win.
    @Test func aLongThreadOfLongCommentsStaysWithinTheDetailsSize() throws {
        let bug = String(repeating: "\u{1F41B}", count: 5000)
        let issue = FakeIssue(comments: (1...30).map { FakeIssue.comment("Comment \($0). \(bug)") })
        let shown = texts(try comments(issue))
        #expect(shown.last?.hasPrefix("Comment 30.") == true && shown.count < 30)
        #expect(shown.joined().utf8.count <= 80 * 1024)
        let view = MyIssuesPanelTests.viewJSON.replacingOccurrences(of: Self.body, with: bug + bug + bug + bug)
        let full = try comments(issue, view: view)
        #expect(texts(full).isEmpty && full?["note"] == .string("30 earlier comments aren't shown."))
    }

    // MARK: - Failures

    @Test func whatCouldNotLoadIsAskedForAgain() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let failures = [
            FakeIssue(status: "Done", commentsFailure: .failed("gh: Timeout")),
            FakeIssue(comments: [FakeIssue.comment("Hi.")], fieldsFailure: .failed("gh: Field 'status' doesn't exist on type 'Issue'")),
        ]
        for issue in failures {
            let shown = try detail(commands(issue), cache: temp.url)
            // The rest still shows.
            #expect(shown["text"] == .string(Self.body))
            #expect(fields(shown).first == (issue.status == nil ? "State=Open" : "State=Done"))
            let section = shown["sections"]?.arrayValue?.first
            #expect(issue.status == nil ? texts(section) == ["Hi."] : section?["note"] == .string("Couldn't load the comments: gh: Timeout"))
            let state: JSONValue = .object(["kind": .string("state")])
            let again = try MyIssuesPanelTests().render(PrintedTree.input(event: state), commands(), cache: temp.url)
            #expect(PrintedTree.rows(again).first?["lazyDetail"] == .bool(true))
        }
    }

    /// An answer without the comments never reads as an issue without any.
    @Test(arguments: [
        (GhAnswer.json("[]"), "gh couldn't read this issue."),
        (.partial(#"{"data":{"repository":{"issue":{"comments":null}}}}"#, error: "gh: Timeout"), "gh: Timeout"),
        (.partial(#"{"data":{"repository":{"issue":null}}}"#, error: "gh: Not Found"), "gh: Not Found"),
    ]) func anAnswerWithoutTheCommentsSaysSo(answer: GhAnswer, reason: String) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let shown = try detail(commands(FakeIssue(commentsFailure: answer)), cache: temp.url)
        #expect(shown["sections"]?.arrayValue?.first?["note"] == .string("Couldn't load the comments: \(reason)"))
        #expect(try !String(contentsOf: temp.url.appending(path: "details.json"), encoding: .utf8).contains("me/app#42"))
    }
}
