import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct WorkItemRecognizerTests {
    private static let direct = "https://github.com/acme/widgets/issues/42"

    @Test func anIssuePageIsItsWorkItem() throws {
        let item = try #require(WorkItemRecognizer.item(for: "https://github.com/Acme/Widgets/issues/42"))
        #expect(item.tracker == .github)
        #expect(item.key == "acme/widgets#42")
        #expect(item.reference == "#42" && item.number == "42")
        #expect(item.repository == "Acme/Widgets")
        #expect(item.url == "https://github.com/Acme/Widgets/issues/42")
    }

    /// Accounts a company manages (Enterprise Managed Users) end in `_` and its short code (#1649).
    @Test func aManagedAccountsIssueIsAWorkItem() {
        #expect(WorkItemRecognizer.item(for: "https://github.com/jane-doe_acme/app/issues/3")?.key == "jane-doe_acme/app#3")
        let long = String(repeating: "a", count: 35)
        #expect(WorkItemRecognizer.item(for: "https://github.com/\(long)_acm/app/issues/3") != nil)
        #expect(WorkItemRecognizer.item(for: "https://github.com/\(long)_acme/app/issues/3") == nil)
    }

    /// Every address of one issue gives the same key.
    @Test(arguments: [
        direct, "https://www.github.com/acme/widgets/issues/42", "HTTPS://GitHub.COM/ACME/Widgets/issues/42", "https://github.com:443/acme/widgets/issues/42",
        "\(direct)/", "\(direct)/events", "\(direct)?notification_referrer_id=x&a=b", "\(direct)#issuecomment-1", "\(direct)?q=1|2#x",
        "https://github.com/orgs/acme/projects/3?pane=issue&itemId=9&issue=acme%7Cwidgets%7C42",
        "https://github.com/orgs/acme/projects/3?pane=issue&itemId=9&issue=acme|widgets|42",
        "https://github.com/orgs/acme/projects/3/views/7?pane=issue&itemId=9&issue=Acme%7CWidgets%7C42",
        "https://github.com/users/ada/projects/1/views/1?issue=acme%7cwidgets%7c42&pane=issue#x",
        "https://github.com/users/ada/projects/1/?pane=issue&issue=acme|widgets|42",
        // Escaped once more: by a redirect, or by `URL` itself when another part of the query needs escaping.
        "https://github.com/orgs/acme/projects/3?pane=issue&issue=acme%257Cwidgets%257C42",
        "https://github.com/orgs/acme/projects/3?filterQuery=a|b&pane=issue&issue=acme%7Cwidgets%7C42",
        "https://github.com/orgs/acme/projects/3?pane=issue&issue=acme%7Cwidgets%7C42&filterQuery=équipe",
    ])
    func everyAddressOfAnIssueIsTheSameItem(_ address: String) throws {
        let item = try #require(WorkItemRecognizer.item(for: address), "\(address)")
        #expect(item.isSameItem(as: try #require(WorkItemRecognizer.item(for: Self.direct))))
        #expect(item.url.lowercased() == Self.direct)
    }

    @Test func differentIssuesDiffer() throws {
        let item = try #require(WorkItemRecognizer.item(for: Self.direct))
        for other in ["https://github.com/acme/widgets/issues/43", "https://github.com/acme/other/issues/42", "https://github.com/ada/widgets/issues/42"] {
            #expect(!item.isSameItem(as: try #require(WorkItemRecognizer.item(for: other))))
        }
    }

    @Test(arguments: [
        // Other pages.
        "https://github.com/acme/widgets", "https://github.com/acme/widgets/issues", "https://github.com/acme/widgets/issues/new",
        "https://github.com/acme/widgets/pull/42", "https://github.com/acme/widgets/pull/42/files", "https://github.com/acme/widgets/discussions/42",
        "https://github.com/orgs/acme/issues/42", "https://github.com/settings/widgets/issues/42",
        // Look-alike hosts and schemes.
        "http://github.com/a/b/issues/1", "https://github.com.evil.com/a/b/issues/1", "https://evilgithub.com/a/b/issues/1", "https://gist.github.com/a/b/issues/1",
        "https://github.com@evil.com/a/b/issues/1", "https://ada@github.com/a/b/issues/1", "https://ada:pw@github.com/a/b/issues/1",
        "https://github%2Ecom/a/b/issues/1", "https://gіthub.com/a/b/issues/1", "https://github.com:444/a/b/issues/1", "https://github.com./a/b/issues/1",
        "ftp://github.com/a/b/issues/1", "github.com/a/b/issues/1", "", "not a link",
        // Hostile owners, repositories and numbers.
        "https://github.com/-a/b/issues/1", "https://github.com/_a/c/issues/1", "https://github.com/a_/c/issues/1", "https://github.com/a_b_c/c/issues/1", "https://github.com/a%2Fb/c/issues/1", "https://github.com/a/b%2Fc/issues/1",
        "https://github.com/a/../issues/1", "https://github.com/a/%2E%2E/issues/1", "https://github.com/a/b;rm/issues/1", "https://github.com/a/.git/issues/1",
        "https://github.com/a/b/issues/0", "https://github.com/a/b/issues/01", "https://github.com/a/b/issues/-1", "https://github.com/a/b/issues/1x",
        "https://github.com/a/b/issues/12345678901", "https://github.com/a/b/issues/١", "https://github.com/a/b/issues/%31",
        // Projects without an issue open, or with a hostile one.
        "https://github.com/orgs/acme/projects/3", "https://github.com/orgs/acme/projects/3?pane=issue&itemId=9",
        "https://github.com/orgs/acme/projects/3?issue=a%7Cb%7C1", "https://github.com/orgs/acme/projects/3?pane=info&issue=a%7Cb%7C1",
        "https://github.com/orgs/acme/projects/3?pane=issue&issue=a%7Cb", "https://github.com/orgs/acme/projects/3?pane=issue&issue=a%7Cb%7C1%7C2",
        "https://github.com/orgs/acme/projects/3?pane=issue&issue=a%7Cb%2Fc%7C1", "https://github.com/orgs/acme/projects/3?pane=issue&issue=..%7Cb%7C1",
        "https://github.com/orgs/acme/projects/3?pane=issue&issue=a%7C..%7C1", "https://github.com/orgs/acme/projects/3?pane=issue&issue=a%257Cb%25252Fc%257C1",
        "https://github.com/orgs/acme/projects/3?pane=issue&issue=orgs%7Cb%7C1", "https://github.com/orgs/acme/projects/3?pane=issue&issue=%7Cb%7C1",
        "https://github.com/orgs/acme/projects/3?pane=issue&issue=a%7Cb%7C1&issue=a%7Cb%7C2",
        "https://github.com/orgs/acme/projects/x?pane=issue&issue=a%7Cb%7C1", "https://github.com/orgs/acme/projects/3/views/x?pane=issue&issue=a%7Cb%7C1",
        "https://github.com/orgs/acme/projects/3/settings?pane=issue&issue=a%7Cb%7C1", "https://github.com/acme/widgets/projects/3?pane=issue&issue=a%7Cb%7C1",
        "https://evil.com/orgs/acme/projects/3?pane=issue&issue=a%7Cb%7C1",
    ])
    func everythingElseIsNone(_ address: String) {
        #expect(WorkItemRecognizer.item(for: address) == nil)
    }

    @Test func anEndlessAddressIsNone() {
        #expect(WorkItemRecognizer.item(for: "\(Self.direct)?q=\(String(repeating: "a", count: 3000))") == nil)
    }

    @Test func aRepositoryAndNumberMakeTheSameItem() throws {
        let item = try #require(WorkItemRecognizer.github(owner: "acme", repository: "widgets", number: "42"))
        #expect(item == WorkItemRecognizer.item(for: Self.direct))
        for (owner, name, number) in [("-a", "b", "1"), ("a", "..", "1"), ("a", "b/c", "1"), ("a", "b", "0"), ("a", "b", "99999999999"), ("users", "b", "1")] {
            #expect(WorkItemRecognizer.github(owner: owner, repository: name, number: number) == nil)
        }
    }
}

/// 245 (#1616): `Session.workItem` and `SessionCreateParams.workItem`.
@Suite(.timeLimit(.minutes(1))) struct WorkItemWireTests {
    private static let golden =
        ##"{"key":"acme/widgets#42","reference":"#42","repository":"acme/widgets","tracker":"github","url":"https://github.com/acme/widgets/issues/42"}"##
    private static let project = ProjectID(host: HostID(rawValue: "h"), local: "p")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self).replacingOccurrences(of: #"\/"#, with: "/")
    }
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T { try PercolatorJSON.decoder().decode(type, from: Data(json.utf8)) }

    private func sessionJSON(_ field: String) -> String {
        #"{\#(field)"id":"h:s","projectID":"h:p","name":"n","workspace":{"root":{}},"status":"idle","agents":[],"#
            + #""createdAt":"1970-01-01T00:00:00.000Z","lastActivityAt":"1970-01-01T00:00:00.000Z"}"#
    }

    @Test func itemGolden() throws {
        let item = try #require(WorkItemRecognizer.item(for: "https://github.com/acme/widgets/issues/42"))
        #expect(try json(item) == Self.golden)
        #expect(try decode(WorkItem.self, Self.golden) == item)
    }

    @Test func aSessionAndACreateCarryIt() throws {
        let item = try #require(WorkItemRecognizer.item(for: "https://github.com/acme/widgets/issues/42"))
        let session = try decode(Session.self, sessionJSON(#""workItem":\#(Self.golden),"#))
        #expect(session.workItem == item)
        #expect(try decode(Session.self, json(session)).workItem == item)
        let params = SessionCreateParams(projectID: Self.project, name: "n", workspace: nil, workItem: item)
        #expect(try decode(SessionCreateParams.self, json(params)) == params)
    }

    /// Older state files and peers have none, and write none.
    @Test func withoutOneNothingIsWritten() throws {
        let session = try decode(Session.self, sessionJSON(""))
        #expect(session.workItem == nil)
        #expect(try !json(session).contains("workItem"))
        #expect(try decode(SessionCreateParams.self, #"{"projectID":"h:p","name":"n"}"#).workItem == nil)
        #expect(try !json(SessionCreateParams(projectID: Self.project, name: "n", workspace: nil)).contains("workItem"))
    }

    @Test(arguments: [
        "7", "null", "{}", #""github""#,
        ##"{"tracker":"github","key":"a/b#1","reference":"#1","repository":"a/b"}"##,
        ##"{"tracker":"github","key":"a/b#2","reference":"#1","repository":"a/b","url":"https://github.com/a/b/issues/1"}"##,
        ##"{"tracker":"github","key":"a/b#1","reference":"#1","repository":"a/b","url":"https://evil.com/a/b/issues/1"}"##,
        ##"{"tracker":"github","key":"a/b#1","reference":"#1","repository":7,"url":"https://github.com/a/b/issues/1"}"##,
        #"{"tracker":"","key":"k","reference":"r","url":"https://x.example/1"}"#,
        #"{"tracker":"Bad Tracker","key":"k","reference":"r","url":"https://x.example/1"}"#,
        #"{"tracker":"youtrack","key":"","reference":"r","url":"https://x.example/1"}"#,
        #"{"tracker":"youtrack","key":"k","reference":"a\nb","url":"https://x.example/1"}"#,
        #"{"tracker":"youtrack","key":"k","reference":"a\u202eb","url":"https://x.example/1"}"#,
        #"{"tracker":"youtrack","key":"k","reference":"r","url":"file:///etc/passwd"}"#,
        #"{"tracker":"youtrack","key":"k","reference":"r","url":"https://a:b@x.example/1"}"#,
    ])
    func aMalformedOneReadsAsNone(_ item: String) throws {
        #expect(try decode(Session.self, sessionJSON(#""workItem":\#(item),"#)).workItem == nil)
        #expect(try decode(SessionCreateParams.self, #"{"projectID":"h:p","name":"n","workItem":\#(item)}"#).workItem == nil)
    }

    @Test func anOverlongOneReadsAsNone() throws {
        let long = String(repeating: "k", count: 513)
        #expect(throws: DecodingError.self) { try decode(WorkItem.self, #"{"tracker":"youtrack","key":"\#(long)","reference":"r","url":"https://x.example/1"}"#) }
    }

    /// A known tracker's shown parts come from its address, never from what the peer claimed beside it.
    @Test func aKnownTrackersPartsAreItsAddresses() throws {
        let claimed = ##"{"tracker":"github","key":"a/b#1","reference":"#999","repository":"x/y","url":"https://github.com/a/b/issues/1"}"##
        let item = try decode(WorkItem.self, claimed)
        #expect(item.reference == "#1" && item.repository == "a/b")
    }

    /// A newer peer's tracker is kept and compares by key.
    @Test func anUnknownTrackerSurvives() throws {
        let raw = #"{"key":"acme/eng-12","reference":"ENG-12","tracker":"youtrack","url":"https://youtrack.example/issue/ENG-12"}"#
        let item = try decode(WorkItem.self, raw)
        #expect(item.tracker.rawValue == "youtrack" && item.number == "ENG-12" && item.repository == nil)
        #expect(try json(item) == raw)
        #expect(item.isSameItem(as: try decode(WorkItem.self, raw)))
        let elsewhere = raw.replacingOccurrences(of: "youtrack\"", with: "shortcut\"")
        #expect(!item.isSameItem(as: try decode(WorkItem.self, elsewhere)))
    }

    /// #1649: the sessions an issue can be shown in, the one to show first.
    @Test func liveSessionsOnWorkItemsAreMostRecentlyActiveFirst() throws {
        let host = HostID(rawValue: "h"), item = try #require(WorkItemRecognizer.item(for: "https://github.com/a/b/issues/1"))
        func session(_ id: String, _ activity: TimeInterval, _ item: WorkItem?, _ status: SessionStatus = .idle) -> Session {
            Session(
                id: SessionID(host: host, local: id), projectID: ProjectID(host: host, local: "p"), name: id, workspace: .root, status: status,
                agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: activity), workItem: item)
        }
        let sessions = [
            session("c", 5, item), session("a", 5, item), session("new", 9, item), session("archived", 20, item, .archived), session("none", 20, nil),
        ]
        #expect(sessions.onWorkItems.map(\.name) == ["new", "a", "c"])
    }
}
