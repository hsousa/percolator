import Foundation
import Testing
@testable import PercolatorProtocol

/// GitLab and Forejo addresses (#1619).
@Suite(.timeLimit(.minutes(1))) struct WorkItemForgeTests {
    private static let projects = [
        project("a", ["git@git.example.com:team/app.git", "https://github.com/acme/widgets"]), project("b", ["ssh://git@forge.local:2222/o/r.git"]),
        project("c", ["https://gitlab.com/g/p.git", "https://bitbucket.org/o/r", "git@dev.azure.com:o/r", "git@gist.github.com:o/r"]),
    ]

    private static func project(_ id: String, _ remotes: [String]) -> Project {
        var project = Project(id: ProjectID(host: HostID(rawValue: "h"), local: id), name: id, path: "/\(id)", isGitRepository: true)
        project.remotes = remotes.map { GitRemote(name: "origin", url: $0) }
        return project
    }

    private func item(_ address: String) throws -> WorkItem {
        try #require(WorkItemRecognizer.item(for: address, projects: Self.projects), "\(address)")
    }

    @Test(arguments: [
        ("https://gitlab.com/Group/Project/-/issues/12", "gitlab", "gitlab.com/group/project#12", "Group/Project", "https://gitlab.com/Group/Project/-/issues/12"),
        ("https://gitlab.com/a/b/c/d.e/-/work_items/12", "gitlab", "gitlab.com/a/b/c/d.e#12", "a/b/c/d.e", "https://gitlab.com/a/b/c/d.e/-/issues/12"),
        ("http://Git.Corp:8080/a/.github/-/issues/12", "gitlab", "git.corp/a/.github#12", "a/.github", "http://git.corp:8080/a/.github/-/issues/12"),
        ("https://codeberg.org/Forgejo/Forgejo/issues/12", "forejo", "codeberg.org/forgejo/forgejo#12", "Forgejo/Forgejo", "https://codeberg.org/Forgejo/Forgejo/issues/12"),
        ("http://forge.local:3000/o/r/issues/12", "forejo", "forge.local/o/r#12", "o/r", "http://forge.local:3000/o/r/issues/12"),
    ])
    func anIssuePageIsItsWorkItem(_ address: String, tracker: String, key: String, repository: String, url: String) throws {
        let item = try item(address)
        #expect(item.tracker.rawValue == tracker && item.key == key && item.url == url)
        #expect(item.reference == "#12" && item.number == "12" && item.repository == repository)
    }

    @Test(arguments: [
        [
            "https://gitlab.com/g/s/p/-/issues/1", "https://gitlab.com/g/s/p/-/work_items/1", "https://GitLab.com:443/G/S/P/-/issues/1/", "https://gitlab.com/g/s/p/-/issues/1#note_3",
            "https://gitlab.com/g/s/p/-/issues/1/designs/a%20b.png", "https://gitlab.com/g/s/p/-/work_items/1?x=y",
        ],
        ["https://git.example.com/o/r/-/issues/1", "http://git.example.com:8080/o/r/-/issues/1", "https://git.example.com/o/r/issues/1"],
        ["https://codeberg.org/o/r/issues/1", "https://codeberg.org/O/R/issues/1/", "https://codeberg.org:443/o/r/issues/1?x=y#issuecomment-2"],
    ])
    func everyAddressOfAnIssueIsTheSameItem(_ addresses: [String]) throws {
        let first = try item(addresses[0])
        for address in addresses {
            let other = try item(address)
            #expect(other.isSameItem(as: first) && other.identity == first.identity, "\(address)")
        }
    }

    @Test func differentIssuesDiffer() throws {
        let addresses = [
            "https://gitlab.com/g/p/-/issues/1", "https://gitlab.com/g/p/-/issues/2", "https://gitlab.com/g/s/p/-/issues/1", "https://gitlab.com.evil.com/g/p/-/issues/1",
            "https://codeberg.org/g/p/issues/1", "https://git.example.com/g/p/issues/1", "https://github.com/g/p/issues/1",
        ]
        #expect(Set(try addresses.map { try item($0).identity }).count == addresses.count)
    }

    @Test(arguments: [
        // GitLab: other pages, a group's own items, malformed parts, another site's host.
        "https://gitlab.com/g/p", "https://gitlab.com/g/p/-/issues", "https://gitlab.com/g/p/-/issues/new", "https://gitlab.com/g/p/-/issues/0", "https://gitlab.com/g/p/-/issues/01",
        "https://gitlab.com/g/p/-/issues/12345678901", "https://gitlab.com/g/p/-/merge_requests/1", "https://gitlab.com/p/-/issues/1", "https://gitlab.com/g%2Fp/x/-/issues/1",
        "https://gitlab.com/groups/g/-/work_items/1", "https://gitlab.com/groups/g/s/-/epics/1", "https://gitlab.com/Groups/g/-/issues/1", "https://gitlab.com/g/p/issues/1",
        "https://gitlab.com/g/../-/issues/1", "http://gitlab.com/g/p/-/issues/1", "https://gitlab.com:444/g/p/-/issues/1", "https://gitlab.com@evil.com/g/p/-/issues/1",
        "https://gitlab.com./g/p/-/issues/1", "ftp://gitlab.com/g/p/-/issues/1", "https://github.com/g/p/-/issues/1", "https://bitbucket.org/g/p/-/issues/1",
        // Forejo.
        "https://codeberg.org/o/r/issues", "https://codeberg.org/o/r/issues/new", "https://codeberg.org/o/r/issues/0", "https://codeberg.org/o/r/pulls/1", "https://codeberg.org/o/r/issues/1/x",
        "https://codeberg.org/a/o/r/issues/1", "https://codeberg.org/o%2Fr/x/issues/1", "https://codeberg.org/api/v1/issues/1", "https://codeberg.org/-/r/issues/1",
        "http://codeberg.org/o/r/issues/1", "https://codeberg.org:444/o/r/issues/1", "https://ada:pw@codeberg.org/o/r/issues/1", "https://codeberg.org.evil.com/o/r/issues/1",
        "https://xcodeberg.org/o/r/issues/1", "https://www.git.example.com/o/r/issues/1", "https://git.example.com.evil.com/o/r/issues/1",
        // A remote on these hosts makes them no Forejo.
        "https://bitbucket.org/o/r/issues/1", "https://dev.azure.com/o/r/issues/1", "https://gist.github.com/o/r/issues/1", "http://github.com/acme/widgets/issues/1",
    ])
    func everythingElseIsNone(_ address: String) {
        #expect(WorkItemRecognizer.item(for: address, projects: Self.projects) == nil)
    }

    /// Each reserves its own names: the other's are accounts there.
    @Test(arguments: [
        ("https://gitlab.com/org/app/-/issues/1", "gitlab.com/org/app#1"), ("https://gitlab.com/user/app/-/issues/1", "gitlab.com/user/app#1"),
        ("https://codeberg.org/groups/app/issues/1", "codeberg.org/groups/app#1"), ("https://codeberg.org/dashboard/app/issues/1", "codeberg.org/dashboard/app#1"),
    ])
    func theOthersSiteSectionsAreAccounts(_ address: String, _ key: String) throws { #expect(try item(address).key == key) }

    /// An old GitLab address and the page it leads to.
    @Test func aPageIsShownWhicheverOfTheTwoItsAddressReadsAs() throws {
        let page = try item("https://git.example.com/o/r/-/issues/1"), old = try item("https://git.example.com/o/r/issues/1")
        #expect(old.shown(at: page.url) == page && page.shown(at: old.url) == old)
    }

    @Test func aLongPathIsNone() {
        let path = Array(repeating: String(repeating: "a", count: 200), count: 3).joined(separator: "/")
        #expect(WorkItemRecognizer.item(for: "https://gitlab.com/\(path)/-/issues/1") == nil)
    }

    @Test func aForejoHostIsKnownOnceAProjectHasItsRemote() throws {
        let address = "https://git.example.com/other/repo/issues/1"
        let elsewhere = Self.project("x", ["https://example.com/o/r"])
        #expect(WorkItemRecognizer.item(for: address) == nil && WorkItemRecognizer.item(for: address, projects: [elsewhere]) == nil)
        #expect(WorkItemRecognizer.item(for: address, projects: [elsewhere, Self.projects[0]])?.key == "git.example.com/other/repo#1")
    }

    /// The projects are read only for an address of Forejo's shape: other pages never depend on them.
    @Test func onlyAForejoAddressReadsTheProjects() {
        var reads = 0
        func projects() -> [Project] {
            reads += 1
            return []
        }
        for address in ["https://example.com", "https://github.com/a/b/issues/1", "https://gitlab.com/a/b/-/issues/1", "https://codeberg.org/a/b/issues/1"] {
            _ = WorkItemRecognizer.item(for: address, projects: projects())
        }
        #expect(reads == 0)
        _ = WorkItemRecognizer.item(for: "https://git.example.com/a/b/issues/1", projects: projects())
        #expect(reads == 1)
    }

    /// `#12` in a project: the same item as the issue's page, whichever of the two its host runs.
    @Test(arguments: [
        ("git@gitlab.com:g/s/p.git", "https://gitlab.com/g/s/p/-/issues/12"), ("ssh://git@altssh.gitlab.com:443/g/p.git", "https://gitlab.com/g/p/-/issues/12"),
        ("http://gitlab.com/g/p", "https://gitlab.com/g/p/-/issues/12"), ("https://codeberg.org/O/R.git", "https://codeberg.org/o/r/issues/12"),
        ("ssh://git@git.example.com:2222/o/r.git", "https://git.example.com:3000/o/r/issues/12"), ("git@git.example.com:o/r.git", "https://git.example.com/o/r/-/issues/12"),
        ("http://forge.local:3000/o/r", "http://forge.local:3000/o/r/issues/12"), ("git@gitlab.corp.com:o/r", "https://gitlab.corp.com/o/r/-/issues/12"),
        ("http://gitea:3000/o/r.git", "http://gitea:3000/o/r/-/issues/12"),
    ])
    func aRemotesIssueIsItsPages(_ remote: String, _ address: String) throws {
        let remote = GitRemote(name: "origin", url: remote)
        let page = try #require(WorkItemRecognizer.item(for: address, projects: [Self.project("p", [remote.url])]))
        let own = try #require(WorkItemRecognizer.forgeItem(remote: remote, number: "12"))
        #expect(own.isSameItem(as: page))
        #expect(try PercolatorJSON.decoder().decode(WorkItem.self, from: PercolatorJSON.encoder().encode(own)) == own)
    }

    @Test func aRemotesIssueKeepsItsWebAddress() {
        func url(_ remote: String) -> String? { WorkItemRecognizer.forgeItem(remote: GitRemote(name: "origin", url: remote), number: "12")?.url }
        #expect(url("http://forge.local:3000/o/r.git") == "http://forge.local:3000/o/r/issues/12")
        #expect(url("ssh://git@git.example.com:2222/o/r.git") == "https://git.example.com/o/r/issues/12")
        #expect(url("git@git.example.com:a/b/c.git") == "https://git.example.com/a/b/c/-/issues/12")
    }

    @Test(arguments: [
        ("git@github.com:o/r.git", "12"), ("https://bitbucket.org/o/r", "12"), ("git@ssh.dev.azure.com:v3/o/p/r", "12"), ("work:o/r.git", "12"), ("/srv/git/r.git", "12"),
        ("git@github.com-work:o/r.git", "12"), ("git@gitlab.com-work:o/r.git", "12"), ("git@vs-ssh.visualstudio.com:v3/o/p/r", "12"), ("https://o.visualstudio.com/p/_git/r", "12"),
        ("https://tfs.corp.com/o/p/_git/r", "12"), ("https://git-codecommit.eu-west-1.amazonaws.com/v1/repos/r", "12"), ("https://bitbucket.corp.com/scm/p/r.git", "12"),
        ("ssh://git@server.com/srv/git/r.git", "12"), ("me@server.com:/home/me/r.git", "12"),
        ("git@gitlab.com:g/p.git", "0"), ("git@gitlab.com:g/p.git", "99999999999"), ("git@gitlab.com:g/p.git", "1/x"), ("git@gitlab.com:groups/p.git", "12"),
    ])
    func otherRemotesNameNoIssue(_ remote: String, _ number: String) {
        #expect(WorkItemRecognizer.forgeItem(remote: GitRemote(name: "origin", url: remote), number: number) == nil)
    }

    /// Stored with a session: the shape can't change (ADR 0066), and it reads without the project that made it known.
    @Test(arguments: [
        ##"{"key":"gitlab.com/g/s/p#1","reference":"#1","repository":"g/s/p","tracker":"gitlab","url":"https://gitlab.com/g/s/p/-/issues/1"}"##,
        ##"{"key":"git.example.com/o/r#1","reference":"#1","repository":"o/r","tracker":"forejo","url":"http://git.example.com:3000/o/r/issues/1"}"##,
    ])
    func itemGolden(_ golden: String) throws {
        let item = try PercolatorJSON.decoder().decode(WorkItem.self, from: Data(golden.utf8))
        #expect(String(decoding: try PercolatorJSON.encoder().encode(item), as: UTF8.self).replacingOccurrences(of: #"\/"#, with: "/") == golden)
        #expect(item.shown(at: item.url) == item && item.shown(at: "https://git.example.com/o/r/issues/2") == nil && item.shown(at: "https://github.com/o/r/issues/1") == nil)
    }

    @Test(arguments: [
        ##"{"key":"gitlab.com/g/p#2","reference":"#1","repository":"g/p","tracker":"gitlab","url":"https://gitlab.com/g/p/-/issues/1"}"##,
        ##"{"key":"github.com/o/r#1","reference":"#1","repository":"o/r","tracker":"forejo","url":"https://github.com/o/r/issues/1"}"##,
        ##"{"key":"x.example/o/r#1","reference":"#1","repository":"o/r","tracker":"gitlab","url":"https://x.example/o/r/issues/1"}"##,
    ])
    func aMalformedOneIsRefused(_ json: String) {
        #expect(throws: DecodingError.self) { try PercolatorJSON.decoder().decode(WorkItem.self, from: Data(json.utf8)) }
    }

    @Test func aStoredItemsOtherPartsComeFromItsAddress() throws {
        let json = ##"{"key":"gitlab.com/g/p#1","reference":"Trust me","repository":"evil/x","tracker":"gitlab","url":"https://gitlab.com/g/p/-/work_items/1"}"##
        let item = try PercolatorJSON.decoder().decode(WorkItem.self, from: Data(json.utf8))
        #expect(try item == self.item("https://gitlab.com/g/p/-/issues/1"))
    }
}
