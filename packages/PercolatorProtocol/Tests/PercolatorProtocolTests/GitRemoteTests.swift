import Foundation
import Testing
@testable import PercolatorProtocol

/// #1411: `RemoteKey` normalisation and `ProjectResolver` matching.
@Suite(.timeLimit(.minutes(1))) struct GitRemoteTests {
    static let host = HostID(rawValue: "h")

    func key(_ text: String) -> String? { RemoteKey(parsing: text)?.description }

    @Test func everySpellingOfOneGitHubRepoIsOneKey() {
        let spellings = [
            "git@github.com:hsousa/percolator.git", "git@github.com:hsousa/percolator", "git@GitHub.com:HSousa/Percolator.git",
            "https://github.com/hsousa/percolator.git", "https://github.com/hsousa/percolator", "https://github.com/hsousa/percolator/",
            "http://user:pw@github.com/hsousa/percolator.git", "ssh://git@github.com/hsousa/percolator.git",
            "ssh://git@github.com:22/hsousa/percolator.git", "git://github.com/hsousa/percolator.git",
            "git+ssh://git@github.com/hsousa/percolator", "github.com:hsousa/percolator.git", "github.com/hsousa/percolator",
            "hsousa/percolator", "  hsousa/percolator  ", "https://github.com./hsousa/percolator", "https://GITHUB.COM/hsousa/percolator.GIT",
            // GitHub's ssh over the https port.
            "ssh://git@ssh.github.com:443/hsousa/percolator.git", "git@ssh.github.com:hsousa/percolator.git",
        ]
        for spelling in spellings {
            #expect(key(spelling) == "github.com/hsousa/percolator", "\(spelling)")
        }
    }

    @Test func portsAreDroppedSoSshAndHttpsMatch() {
        #expect(key("ssh://git@git.example.com:2222/team/app.git") == "git.example.com/team/app")
        #expect(key("https://git.example.com:8443/team/app") == "git.example.com/team/app")
    }

    @Test func gitLabSubgroupsKeepEveryPathSegment() {
        #expect(key("ssh://git@altssh.gitlab.com:443/group/sub/repo.git") == "gitlab.com/group/sub/repo")
        #expect(key("git@gitlab.com:group/sub/deeper/repo.git") == "gitlab.com/group/sub/deeper/repo")
        #expect(key("https://gitlab.com/group/sub/repo") == "gitlab.com/group/sub/repo")
        #expect(key("gitlab.com/group/sub/repo") == "gitlab.com/group/sub/repo")
    }

    @Test func aWebPageOfARepoReadsAsTheRepo() {
        #expect(key("https://github.com/hsousa/percolator/issues/1411") == "github.com/hsousa/percolator")
        #expect(key("https://github.com/hsousa/percolator/pull/12/files") == "github.com/hsousa/percolator")
        #expect(key("https://github.com/hsousa/percolator/tree/main/docs") == "github.com/hsousa/percolator")
        #expect(key("https://gitlab.com/group/sub/repo/-/merge_requests/3") == "gitlab.com/group/sub/repo")
        #expect(key("https://bitbucket.org/team/repo/pull-requests/4") == "bitbucket.org/team/repo")
        // A GitHub repo named like a suffix keeps it: only segments after owner/repo are cut.
        #expect(key("https://github.com/owner/issues/issues/1") == "github.com/owner/issues")
        // Self-hosted hosts are cut only at GitLab's `-`, never at words that could be subgroups.
        #expect(key("https://git.example.com/group/tree/repo") == "git.example.com/group/tree/repo")
        // Every GitHub page past owner/repo, named or not.
        #expect(key("https://github.com/acme/demo/discussions/5") == "github.com/acme/demo")
        #expect(key("github.com/acme/demo/labels") == "github.com/acme/demo")
        // A bare page's query and fragment are not path.
        #expect(key("github.com/acme/demo#readme") == "github.com/acme/demo")
        #expect(key("acme/demo?tab=readme") == "github.com/acme/demo")
    }

    @Test func credentialsAreStrippedFromSchemeURLsOnly() {
        #expect(GitRemote.withoutCredentials("https://x-access-token:ghp_abc@github.com/acme/demo.git")
            == "https://github.com/acme/demo.git")
        #expect(GitRemote.withoutCredentials("https://oauth2:t@gitlab.com/g/r") == "https://gitlab.com/g/r")
        #expect(GitRemote.withoutCredentials("ssh://git@host:22/o/r") == "ssh://host:22/o/r")
        // An `@` past the authority is path, and scp-style or plain URLs stay.
        #expect(GitRemote.withoutCredentials("https://h.com/o/r@v2") == "https://h.com/o/r@v2")
        #expect(GitRemote.withoutCredentials("git@github.com:o/r.git") == "git@github.com:o/r.git")
        #expect(GitRemote.withoutCredentials("https://github.com/o/r") == "https://github.com/o/r")
    }

    @Test func localPathsAndOtherSchemesReadNil() {
        for text in ["/srv/git/repo.git", "../repo", "./a/b", "file:///srv/git/repo.git", "ftp://h.com/a/b", "repo", ""] {
            #expect(key(text) == nil, "\(text)")
        }
    }

    @Test func tooFewSegmentsOrDotSegmentsReadNil() {
        for text in [
            "git@github.com:percolator.git", "https://github.com/hsousa", "github.com/hsousa", "a/b/c",
            "https://github.com/hsousa/../percolator", "https://github.com/./percolator", "git@github.com:hsousa//percolator",
            "https://github.com/hsousa/.git",
        ] {
            #expect(key(text) == nil, "\(text)")
        }
    }

    @Test func hostileInputReadsNil() {
        let long = "github.com/o/" + String(repeating: "r", count: GitRemote.maxURLLength)
        for text in [
            long, "git@github.com:o/r\u{0}", "https://github.com/o/r\n", "o/r\u{202E}", "o /r", "https://exa_mple.com/o/r",
            "git@[::1]:o/r", "https://-bad.com/o/r", "https://bad..com/o/r", "git@:o/r",
            "o/" + String(repeating: "x", count: 256),
        ] {
            #expect(key(text) == nil, "\(text.prefix(40))")
        }
    }

    @Test func anSshAliasStaysItsOwnHost() {
        #expect(key("github-work:hsousa/percolator.git") == "github-work/hsousa/percolator")
    }

    func project(_ local: String, _ name: String, remotes: [String]?) -> Project {
        Project(
            id: ProjectID(host: Self.host, local: local), name: name, path: "/\(local)", isGitRepository: remotes != nil,
            remotes: remotes?.enumerated().map { GitRemote(name: "r\($0.offset)", url: $0.element) })
    }

    @Test func resolveFindsOneSeveralOrNone() throws {
        let key = try #require(RemoteKey(parsing: "hsousa/percolator"))
        let main = project("a", "Percolator", remotes: ["git@github.com:hsousa/percolator.git"])
        let fork = project("b", "fork", remotes: ["git@github.com:me/percolator.git", "https://github.com/hsousa/percolator"])
        let other = project("c", "Other", remotes: ["git@github.com:hsousa/other.git"])
        let plain = project("d", "Plain", remotes: nil)
        #expect(ProjectResolver.matches(key, in: [main, other, plain]).map(\.id) == [main.id])
        // Every remote counts (a fork's upstream), sorted by name.
        #expect(ProjectResolver.matches(key, in: [main, fork, other]).map(\.id) == [fork.id, main.id])
        #expect(ProjectResolver.matches(key, in: [other, plain]).isEmpty)
    }

    @Test func resolveTiesOnNameBreakByID() throws {
        let key = try #require(RemoteKey(parsing: "o/r"))
        let second = project("b", "Same", remotes: ["o/r"])
        let first = project("a", "same", remotes: ["o/r"])
        #expect(ProjectResolver.matches(key, in: [second, first]).map(\.id) == [first.id, second.id])
    }

    @Test func aRemoteWithAnUnreadableURLNeverMatches() throws {
        let key = try #require(RemoteKey(parsing: "o/r"))
        #expect(ProjectResolver.matches(key, in: [project("a", "A", remotes: ["/local/o/r"])]).isEmpty)
    }
}
