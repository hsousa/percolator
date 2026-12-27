import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// What a first prompt is about (#1616).
@Suite(.timeLimit(.minutes(1))) struct PromptWorkItemTests {
    private static let link = "https://github.com/acme/widgets/issues/42"
    private static let panel = "https://github.com/orgs/acme/projects/3?pane=issue&issue=acme|widgets|42"
    private static let origin = [GitRemote(name: "origin", url: "git@github.com:Hub/Repo.git")]

    private func key(
        _ prompt: String, references: [ReferenceConfig] = ResolvedAutoName.builtInReferences, remotes: [GitRemote] = origin, projects: [Project] = []
    ) async -> String? {
        await PromptWorkItem.item(in: prompt, references: references, remotes: remotes, projects: projects)?.key
    }

    @Test(arguments: ["/ptr:issue 12", "/ptr:issue #12", "#12", "  #12\n", "/cmd 12. Proceed with your best guess", "/cmd #12, then run #7", "[Image #1] #12"])
    func aReferenceIsTheProjectsIssue(_ prompt: String) async {
        #expect(await key(prompt) == "hub/repo#12")
    }

    @Test(arguments: [
        link, "/ptr:issue \(link)", "Look at \(link).", "Fix [this](\(link)) please", "<\(link)>", "**\(link)**", "(see \(link)#issuecomment-1)", "\"\(link)\"",
        panel, "\(link) and again \(panel)", "\(link) after https://github.com/acme/widgets/pull/41 and https://example.com",
        "HTTPS://github.com/acme/widgets/issues/42", "Fix “\(link)”", "\(link)…", "\(link)—then ship", "\(link)。", "\(link)を直して",
    ])
    func oneIssueLinkIsThatIssue(_ prompt: String) async {
        #expect(await key(prompt) == "acme/widgets#42")
        #expect(await key(prompt, remotes: []) == "acme/widgets#42")
    }

    @Test(arguments: [
        "", "Fix the flaky sync", "fix #2 in the parser", "Follow up on #12", "#12 #13", "/cmd fix #12", "/tmp/x 12", "/tmp 12 files are left behind", "[Image #1]", "color #000000",
        "\(link) and https://github.com/acme/widgets/issues/43", "\(link) and “https://github.com/acme/widgets/issues/43”",
        "https://github.com/acme/widgets/pull/42", "http://github.com/acme/widgets/issues/42",
        "https://github.com.evil.com/acme/widgets/issues/42",
    ])
    func anythingElseIsNone(_ prompt: String) async {
        #expect(await key(prompt) == nil)
    }

    /// Linear and Jira (#1618): links only, a bare key names no site.
    @Test(arguments: [
        ("https://linear.app/acme/issue/ENG-1/fix-it", "acme/eng-1"), ("/work https://linear.app/acme/issue/ENG-1/fix-it. Go", "acme/eng-1"),
        ("https://acme.atlassian.net/jira/software/projects/ENG/boards/1?selectedIssue=ENG-1", "acme.atlassian.net/eng-1"),
        ("/work http://jira.local:8080/browse/ENG-1", "jira.local:8080/eng-1"), ("http://x.example/browse/ENG-1 = HTTPS://x.example/browse/ENG-1", "x.example/eng-1"),
        ("http://x.example/browse/ENG-1 and https://linear.app/acme/issue/ENG-1", nil), ("ENG-123", nil), ("/work ENG-123", nil),
        ("\(link) (tracked in https://linear.app/acme/issue/ENG-1)", nil),
    ] as [(String, String?)])
    func aLinearOrJiraLinkIsThatIssue(_ prompt: String, _ expected: String?) async {
        #expect(await key(prompt) == expected)
    }

    /// The command's argument says what the work is; a link in the instructions doesn't.
    @Test func aCommandsArgumentWinsOverALink() async {
        #expect(await key("/cmd 12 as in \(Self.link)") == "hub/repo#12")
        #expect(await key("/cmd 12 as in \(Self.link)", remotes: []) == nil)
    }

    @Test func aReferenceNeedsARemoteWithIssues() async {
        #expect(await key("#12", remotes: []) == nil)
        #expect(await key("#12", remotes: [GitRemote(name: "origin", url: "git@bitbucket.org:g/r.git")]) == nil)
        #expect(await key("#12", remotes: [GitRemote(name: "origin", url: "work:g/r.git")]) == nil, "an ssh alias names no site")
        #expect(await key("#12", remotes: [GitRemote(name: "origin", url: "https://github.com/-bad/r")]) == nil)
        #expect(await key("#99999999999") == nil)
    }

    /// The order `gh` reads them in, so the item is the issue the namer looks up.
    @Test func severalRemotesAreReadInGhsOrder() async {
        func remote(_ name: String) -> GitRemote { GitRemote(name: name, url: "https://github.com/o/\(name)") }
        let gitlab = GitRemote(name: "upstream", url: "https://gitlab.com/g/r")
        #expect(await key("#1", remotes: [remote("fork"), remote("origin"), remote("github"), remote("upstream")]) == "o/upstream#1")
        #expect(await key("#1", remotes: [remote("fork"), remote("origin"), remote("github")]) == "o/github#1")
        #expect(await key("#1", remotes: [remote("fork"), remote("origin"), gitlab]) == "o/origin#1")
        #expect(await key("#1", remotes: [remote("work"), remote("alice")]) == "o/alice#1")
    }

    /// GitLab and Forejo (#1619): only without a GitHub remote, whose issue `gh` reads.
    @Test(arguments: ["#12", "/work 12. Go"]) func aReferenceIsTheGitLabOrForejoRemotes(_ prompt: String) async {
        func remote(_ name: String, _ host: String) -> GitRemote { GitRemote(name: name, url: "git@\(host):o/\(name).git") }
        #expect(await key(prompt, remotes: [remote("origin", "gitlab.com")]) == "gitlab.com/o/origin#12")
        #expect(await key(prompt, remotes: [remote("origin", "git.example.com")]) == "git.example.com/o/origin#12")
        #expect(await key(prompt, remotes: [remote("alice", "codeberg.org"), remote("origin", "codeberg.org")]) == "codeberg.org/o/origin#12")
        #expect(await key(prompt, remotes: [remote("origin", "codeberg.org"), remote("upstream", "gitlab.com")]) == "gitlab.com/o/upstream#12")
        #expect(await key(prompt, remotes: [remote("upstream", "bitbucket.org"), remote("origin", "gitlab.com")]) == "gitlab.com/o/origin#12")
        #expect(await key(prompt, remotes: [remote("upstream", "gitlab.com"), remote("mirror", "github.com")]) == "o/mirror#12")
    }

    @Test func aForejoLinkNeedsAProjectsRemote() async {
        let host = HostID(rawValue: "h"), link = "https://git.example.com/o/r/issues/12"
        var project = Project(id: ProjectID(host: host, local: "p"), name: "p", path: "/p", isGitRepository: true)
        project.remotes = [GitRemote(name: "origin", url: "git@git.example.com:x/y.git")]
        #expect(await key("Fix \(link).") == nil)
        #expect(await key("Fix \(link).", projects: [project]) == "git.example.com/o/r#12")
        #expect(await key("Fix https://gitlab.com/g/s/p/-/issues/3, now") == "gitlab.com/g/s/p#3")
    }

    /// A project whose numbers mean something else (or nothing) keeps only links.
    @Test func configuredReferencesReplaceTheIssueNumber() async {
        let tickets = [ReferenceConfig(pattern: #"#(?<id>\d+)"#, label: "T{id}", resolve: nil)]
        #expect(await key("#12", references: tickets) == nil)
        #expect(await key("#12", references: []) == nil)
        #expect(await key(Self.link, references: []) == "acme/widgets#42")
    }
}

/// `Session.workItem` through `session.create` (#1616).
@Suite(.timeLimit(.minutes(1))) struct SessionWorkItemTests {
    private func fixture(remote: String? = "https://github.com/hub/repo.git", recordConversations: Bool = false) async throws -> (ManagerFixture, Project) {
        let f = try await ManagerFixture.make(recordConversations: recordConversations)
        if let remote { try await GitFixture.git(["remote", "add", "origin", remote], in: f.repo) }
        return (f, try await f.manager.addProject(path: f.repo.path))
    }

    private func create(_ f: ManagerFixture, _ project: Project, name: String = "", prompt: String?, item: WorkItem? = nil) async throws -> Session {
        if prompt != nil { try f.fake.enqueue(FakeLine.textTurn(reply: "On it")) }
        let session = try await f.manager.createSession(
            SessionCreateParams(projectID: project.id, name: name, workspace: .root, prompt: prompt, autoName: false, workItem: item)
        ).session
        await f.agents.stop(session.agents.map(\.id))
        return session
    }

    @Test func aFirstPromptSetsItAndItSurvivesARestart() async throws {
        let (f, project) = try await fixture()
        defer { f.temp.remove() }
        let session = try await create(f, project, prompt: "/ptr:issue 12")
        #expect(session.workItem?.key == "hub/repo#12")
        await f.store.flush()
        #expect(try StateRows.session(f.paths, session.id)?.workItem == session.workItem)
        #expect(session.workItem != nil)
    }

    @Test func aTypedNameChangesNothing() async throws {
        let (f, project) = try await fixture()
        defer { f.temp.remove() }
        #expect(try await create(f, project, name: "Mine", prompt: "#12").workItem?.key == "hub/repo#12")
    }

    @Test func theClientsItemWins() async throws {
        let (f, project) = try await fixture()
        defer { f.temp.remove() }
        let item = try #require(WorkItemRecognizer.item(for: "https://github.com/acme/widgets/issues/42"))
        #expect(try await create(f, project, prompt: "#12", item: item).workItem == item)
        #expect(try await create(f, project, name: "No prompt", prompt: nil, item: item).workItem == item)
    }

    /// #1619: `#12`, and a link to another repository on the remote's host.
    @Test(arguments: [("#12", "git.example.com/hub/repo#12"), ("See https://git.example.com:3000/o/r/issues/3", "git.example.com/o/r#3")])
    func aForejoRemoteMakesItsHostKnown(_ prompt: String, _ expected: String) async throws {
        let (f, project) = try await fixture(remote: "ssh://git@git.example.com:2222/hub/repo.git")
        defer { f.temp.remove() }
        let session = try await create(f, project, prompt: prompt)
        #expect(session.workItem?.key == expected)
        await f.store.flush()
        #expect(try StateRows.session(f.paths, session.id)?.workItem == session.workItem)
    }

    /// `gh repo set-default` decides which repository `gh` reads, so it decides the item too.
    @Test(arguments: [("origin", "base", "me/app#12"), ("origin", "org/other", "org/other#12"), ("upstream", "base", "org/app#12"), ("origin", "not a repo", "org/app#12")])
    func ghsDefaultRepositoryComesFirst(_ remote: String, _ value: String, _ expected: String) async throws {
        let (f, _) = try await fixture(remote: "https://github.com/me/app.git")
        defer { f.temp.remove() }
        try await GitFixture.git(["remote", "add", "upstream", "https://github.com/org/app.git"], in: f.repo)
        try await GitFixture.git(["config", "remote.\(remote).gh-resolved", value], in: f.repo)
        let project = try #require(await f.store.projects.first)
        await f.manager.refreshRemotes(project.id)
        #expect(try await create(f, project, prompt: "#12").workItem?.key == expected)
    }

    @Test func noItemWithoutAGitHubRemoteOrAPrompt() async throws {
        let (f, project) = try await fixture(remote: nil)
        defer { f.temp.remove() }
        #expect(try await create(f, project, prompt: "#12").workItem == nil)
        #expect(try await create(f, project, name: "#12", prompt: nil).workItem == nil)
    }

    /// A fork is its own work: the item is set only by a create or its first prompt.
    @Test func aForkHasNone() async throws {
        let (f, project) = try await fixture(recordConversations: true)
        defer { f.temp.remove() }
        let item = try #require(WorkItemRecognizer.item(for: "https://github.com/acme/widgets/issues/42"))
        let source = try await create(f, project, name: "Source", prompt: nil, item: item)
        try await f.installForkSource(source)
        f.recordForkSourceRows(source)
        #expect(source.workItem == item)
        #expect(try await f.fork(source).session.workItem == nil)
    }
}
