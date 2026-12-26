import Foundation
import Testing
@testable import PercolatorProtocol

/// Linear and Jira addresses (#1618): formats from their documentation and public sites.
@Suite(.timeLimit(.minutes(1))) struct WorkItemKeyedTrackerTests {
    private static let cloud = "https://acme.atlassian.net"

    private func item(_ address: String) throws -> WorkItem { try #require(WorkItemRecognizer.item(for: address), "\(address)") }

    @Test(arguments: [
        ("https://linear.app/Acme/issue/ENG-123/fix-the-crash", "linear", "acme/eng-123", "ENG-123", "https://linear.app/Acme/issue/ENG-123"),
        ("\(cloud)/browse/ENG-123", "jira", "acme.atlassian.net/eng-123", "ENG-123", "\(cloud)/browse/ENG-123"),
        ("https://Issues.Example.org/jira/browse/MY_APP2-7", "jira", "issues.example.org/jira/my_app2-7", "MY_APP2-7", "https://issues.example.org/jira/browse/MY_APP2-7"),
        ("http://jira:8080/browse/ENG-1", "jira", "jira:8080/eng-1", "ENG-1", "http://jira:8080/browse/ENG-1"),
    ])
    func anIssuePageIsItsWorkItem(_ address: String, tracker: String, key: String, reference: String, url: String) throws {
        let item = try item(address)
        #expect(item.tracker.rawValue == tracker && item.key == key && item.url == url)
        #expect(item.reference == reference && item.number == reference && item.repository == nil)
    }

    @Test(arguments: ["ABCD-123", "A-1", "AB2-7", "ABCDEFGHIJ-1234567890"])
    func linearTeamKeysHaveAnyUsualLength(_ key: String) throws {
        #expect(try item("https://linear.app/acme/issue/\(key)").reference == key)
    }

    /// Every address of one issue gives the same key.
    @Test(arguments: [
        ["https://linear.app/acme/issue/ENG-1", "https://linear.app/acme/issue/ENG-1/", "https://linear.app/ACME/issue/ENG-1/an-old-title", "https://linear.app/acme/issue/ENG-1/caf%C3%A9#comment-1a", "https://www.linear.app/acme/issue/ENG-1?x=y"],
        [
            "\(cloud)/browse/ENG-1", "\(cloud)/browse/ENG-1/", "\(cloud)/browse/ENG-1?focusedCommentId=3#c", "https://ACME.atlassian.net:443/browse/ENG-1",
            "\(cloud)/jira/software/projects/ENG/boards/1?selectedIssue=ENG-1", "\(cloud)/jira/software/c/projects/ENG/boards/1?selectedIssue=ENG-1",
            "\(cloud)/jira/software/projects/OPS/boards/12/backlog?epics=visible&selectedIssue=ENG-1", "\(cloud)/jira/software/c/projects/ENG/boards/1/backlog?selectedIssue=ENG-1#x",
        ],
        [
            "https://x.example/jira/browse/ENG-1", "http://x.example/jira/browse/ENG-1", "http://x.example:80/jira/browse/ENG-1",
            "https://x.example/jira/secure/RapidBoard.jspa?rapidView=3&view=detail&selectedIssue=ENG-1",
        ],
        ["https://x.example/browse/ENG-1", "https://x.example/secure/RapidBoard.jspa?selectedIssue=ENG-1&rapidView=3"],
    ])
    func everyAddressOfAnIssueIsTheSameItem(_ addresses: [String]) throws {
        let first = try item(addresses[0])
        for address in addresses { #expect(try item(address).isSameItem(as: first), "\(address)") }
    }

    @Test func differentIssuesDiffer() throws {
        let addresses = [
            "https://linear.app/acme/issue/ENG-1", "https://linear.app/other/issue/ENG-1", "https://linear.app/acme/issue/ENG-2", "\(Self.cloud)/browse/ENG-1",
            "https://other.atlassian.net/browse/ENG-1", "https://x.example/browse/ENG-1", "https://x.example/jira/browse/ENG-1", "https://x.example:8443/browse/ENG-1",
        ]
        #expect(Set(try addresses.map { try item($0).key }).count == addresses.count)
    }

    @Test(arguments: [
        // Linear: other pages, malformed keys, look-alikes.
        "https://linear.app", "https://linear.app/features", "https://linear.app/docs/issues", "https://linear.app/pricing/issue", "https://linear.app/acme/team/ENG/active",
        "https://linear.app/acme/project/launch-1", "https://linear.app/acme/issue", "https://linear.app/acme/issue/new", "https://linear.app/acme/issues/ENG-1",
        "https://linear.app/acme/issue/eng-1", "https://linear.app/acme/issue/ENG-0", "https://linear.app/acme/issue/ENG-01", "https://linear.app/acme/issue/ENG", "https://linear.app/acme/issue/ENG-1x",
        "https://linear.app/acme/issue/2A-1", "https://linear.app/acme/issue/ABCDEFGHIJK-1", "https://linear.app/acme/issue/ENG-1/a/b", "https://linear.app/a%2Fb/issue/ENG-1",
        "https://linear.app/-a/issue/ENG-1", "https://linear.app/browse/ENG-1", "https://docs.linear.app/browse/ENG-1", "http://linear.app/acme/issue/ENG-1", "https://linear.app:444/acme/issue/ENG-1",
        "https://linear.app.evil.com/acme/issue/ENG-1", "https://linear.app@evil.com/acme/issue/ENG-1", "https://ada@linear.app/acme/issue/ENG-1", "https://linear.app./acme/issue/ENG-1",
        // Jira Cloud.
        "\(cloud)/browse/eng-1", "\(cloud)/browse/ENG", "\(cloud)/browse/E-1", "\(cloud)/browse/ENG-0", "\(cloud)/browse/ENG-1/x", "\(cloud)/jira/browse/ENG-1", "\(cloud)/browse/ENG%2D1",
        "\(cloud)/jira/software/projects/ENG/boards/1", "\(cloud)/jira/software/projects/ENG/boards/1/backlog", "\(cloud)/jira/software/projects/ENG/boards/1?selectedIssue=eng-1",
        "\(cloud)/jira/software/projects/ENG/boards/1?selectedIssue=ENG-1&selectedIssue=ENG-2", "\(cloud)/jira/software/projects/ENG/boards/x?selectedIssue=ENG-1",
        "\(cloud)/jira/software/projects/ENG/boards/1/reports?selectedIssue=ENG-1", "\(cloud)/jira/software/projects/eng/boards/1?selectedIssue=ENG-1", "\(cloud)/jira/software/projects/ENG/settings?selectedIssue=ENG-1",
        "\(cloud)/jira/software/x/projects/ENG/boards/1?selectedIssue=ENG-1", "\(cloud)/wiki/x?selectedIssue=ENG-1", "http://acme.atlassian.net/browse/ENG-1", "https://acme.atlassian.net:444/browse/ENG-1",
        "https://atlassian.net/browse/ENG-1", "https://a.b.atlassian.net/browse/ENG-1",
        // Self-hosted.
        "https://x.example/browse", "https://x.example/browse/eng-1", "https://x.example/browse/ENG-1/x", "https://x.example/a/b/browse/ENG-1", "https://x.example/a%2Fb/browse/ENG-1",
        "https://x.example/projects/ENG/issues/ENG-1", "https://x.example/secure/RapidBoard.jspa?rapidView=1", "https://x.example/secure/Dashboard.jspa?selectedIssue=ENG-1",
        "https://x.example/jira/software/projects/ENG/boards/1?selectedIssue=ENG-1", "https://ada:pw@x.example/browse/ENG-1", "https://x.example./browse/ENG-1", "ftp://x.example/browse/ENG-1",
        "https://github.com/browse/ABC-1", "https://www.github.com/browse/ABC-1", "https://github.com./browse/ABC-1", "ENG-123",
    ])
    func everythingElseIsNone(_ address: String) {
        #expect(WorkItemRecognizer.item(for: address) == nil)
    }

    /// Stored with a session: the shape can't change (ADR 0066).
    @Test(arguments: [
        #"{"key":"acme/eng-1","reference":"ENG-1","tracker":"linear","url":"https://linear.app/acme/issue/ENG-1"}"#,
        #"{"key":"x.example/jira/eng-1","reference":"ENG-1","tracker":"jira","url":"http://x.example/jira/browse/ENG-1"}"#,
    ])
    func itemGolden(_ golden: String) throws {
        let item = try PercolatorJSON.decoder().decode(WorkItem.self, from: Data(golden.utf8))
        #expect(String(decoding: try PercolatorJSON.encoder().encode(item), as: UTF8.self).replacingOccurrences(of: #"\/"#, with: "/") == golden)
        #expect(try self.item(item.url) == item)
    }

    @Test(arguments: [
        #"{"key":"acme/eng-2","reference":"ENG-1","tracker":"linear","url":"https://linear.app/acme/issue/ENG-1"}"#,
        #"{"key":"x.example/eng-1","reference":"ENG-1","tracker":"linear","url":"https://x.example/browse/ENG-1"}"#,
        #"{"key":"x.example/eng-1","reference":"ENG-1","tracker":"jira","url":"https://x.example/ENG-1"}"#,
    ])
    func aMalformedOneIsRefused(_ json: String) {
        #expect(throws: DecodingError.self) { try PercolatorJSON.decoder().decode(WorkItem.self, from: Data(json.utf8)) }
    }

    @Test func thePromptNamesTheKeyAndNoRepository() throws {
        let item = try item("https://linear.app/acme/issue/ENG-1/x")
        #expect(IssuePrompt.fill("{n} {ref} [{repo}] {title} {url}", item: item, title: "T") == "ENG-1 ENG-1 [] T https://linear.app/acme/issue/ENG-1")
    }
}
