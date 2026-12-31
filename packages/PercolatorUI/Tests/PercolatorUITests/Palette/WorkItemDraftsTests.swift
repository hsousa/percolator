import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// New Session on an issue (#1617): its own draft, the prompt filled in from the project's template, its title in time.
@MainActor @Suite(.timeLimit(.minutes(1))) struct WorkItemDraftsTests {
    let source = FakeNewSessionSource()
    let app = PaletteFixtures.project("p1", name: "App")
    let site = PaletteFixtures.project("p2", name: "Site")
    let drafts = WorkItemDrafts()

    init() { source.projects = [app, site] }

    static func item(_ number: Int = 42) throws -> WorkItem {
        try #require(WorkItemRecognizer.item(for: "https://github.com/acme/widgets/issues/\(number)"))
    }

    private func draft(_ item: WorkItem, title: String? = "Crash", project: Project? = nil) throws -> NewSessionDraft {
        try #require(drafts.draft(for: item, title: title, on: .local, source: source, project: (project ?? app).id))
    }

    @Test func theDraftIsFilledInAndItsCreateNamesTheIssue() async throws {
        let item = try Self.item(), draft = try draft(item)
        #expect(draft.prompt == "Work on #42: Crash\n\(item.url)")
        #expect(draft.workItemTitle == "Crash" && draft.projectID == app.id)
        #expect(await draft.create(prompt: draft.prompt))
        #expect(source.created.first?.workItem == item)
    }

    @Test func aPlainNewSessionNamesNoIssue() async {
        let draft = NewSessionDraft(host: .local, project: app.id, source: source)
        draft.startWorkItem(title: "x")
        #expect(draft.prompt.isEmpty && !draft.holdsOnlyFilledPrompt)
        #expect(await draft.create(prompt: "p"))
        #expect(source.created.first?.workItem == nil)
    }

    @Test func anotherProjectsTemplateReplacesOnlyAnUneditedPrompt() throws {
        var templated = site
        templated.settings = NewSessionDraftTests.settings([.issuePrompt: "/fix {n}"])
        source.projects = [app, templated]
        let untouched = try draft(Self.item())
        untouched.setProject(site.id)
        #expect(untouched.prompt == "/fix 42")
        let edited = try draft(Self.item(7))
        edited.seed("my words")
        edited.setProject(site.id)
        #expect(edited.prompt == "my words")
    }

    @Test func theHostsTemplateFillsAProjectWithoutOne() throws {
        source.hostSettings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, issuePrompt: "Do {ref}")
        #expect(try draft(Self.item()).prompt == "Do #42")
    }

    @Test func askingAgainKeepsWhatThePersonWroteAndItsProject() throws {
        let item = try Self.item(), first = try draft(item, title: nil)
        #expect(first.prompt == "Work on #42\n\(item.url)")
        #expect(drafts.project(of: item, on: .local, source: source) == nil)
        #expect(try draft(item) === first && first.prompt.contains("Crash"), "the title found since")
        first.setProject(site.id)
        first.seed("my words")
        let project = try #require(drafts.project(of: item, on: .local, source: source))
        #expect(project == site.id)
        #expect(try draft(item, title: "New", project: site) === first && first.prompt == "my words" && first.workItemTitle == "New")
        first.seed(" ")
        #expect(try draft(item).prompt.hasPrefix("Work on #42"), "an emptied one is filled in again")
    }

    @Test func eachIssueHasItsOwnAndUnusedOnesGo() throws {
        let edited = try draft(Self.item(1))
        edited.seed("half typed")
        _ = try draft(Self.item(2))
        let third = try draft(Self.item(3))
        #expect(Set(drafts.drafts.map(ObjectIdentifier.init)) == [ObjectIdentifier(edited), ObjectIdentifier(third)])
    }

    @Test func aCreateInFlightIsLeftToFinishAndABlankOneTakesItsPlace() async throws {
        let item = try Self.item(), first = try draft(item)
        source.holdsCreate = true
        let create = Task { await first.create(prompt: "p") }
        #expect(await waitFor { source.created.count == 1 })
        #expect(try draft(item) !== first)
        source.release()
        #expect(await create.value)
    }

    @Test func aRefusedCreateKeepsItsMessageWhenAnotherIssueWasAsked() async throws {
        let first = try draft(Self.item(1))
        first.seed("my words")
        source.holdsCreate = true
        source.refusal = ProtocolError(code: .branchExists, message: "taken")
        let composer = first.composerDraft!
        guard case .send(let outgoing) = composer.press("my words") else { Issue.record("not sent"); return }
        let sent = Task { await composer.send("my words", attachments: outgoing) }
        #expect(await waitFor { source.created.count == 1 && first.prompt.isEmpty })
        _ = try draft(Self.item(2))
        source.release()
        #expect(await sent.value == false)
        #expect(try draft(Self.item(1)) === first && first.prompt == "my words")
    }

    @Test func aTemplateThatFillsToNothingClearsTheLastProjectsPrompt() throws {
        var templated = site
        templated.settings = NewSessionDraftTests.settings([.issuePrompt: "{title}"])
        source.projects = [app, templated]
        let draft = try draft(Self.item(), title: nil)
        draft.setProject(site.id)
        #expect(draft.prompt.isEmpty && draft.holdsOnlyFilledPrompt)
        draft.setProject(app.id)
        #expect(draft.prompt.hasPrefix("Work on #42"))
    }

    @Test func draftsGoWithTheirProjectTheirHostAndTheirStore() throws {
        let first = try draft(Self.item())
        #expect(drafts.draft(for: try Self.item(), title: nil, on: .local, source: source, project: ProjectID(host: app.id.host, local: "gone")) == nil)
        drafts.prune(on: PaletteFixtures.studio, projects: [])
        drafts.prune(on: .local, projects: [app.id])
        drafts.prune([.local: .init(source: source, projects: nil)])
        #expect(drafts.drafts.map(ObjectIdentifier.init) == [ObjectIdentifier(first)])
        drafts.prune(on: .local, projects: [site.id])
        #expect(drafts.drafts.isEmpty)
        _ = try draft(Self.item())
        drafts.prune([.local: .init(source: FakeNewSessionSource(), projects: nil)])
        #expect(drafts.drafts.isEmpty)
        _ = try draft(Self.item())
        drafts.prune(hosts: [PaletteFixtures.studio])
        #expect(drafts.drafts.isEmpty)
        _ = try draft(Self.item())
        drafts.removeAll()
        #expect(drafts.drafts.isEmpty)
        let replaced = try draft(Self.item()), other = FakeNewSessionSource()
        other.projects = [app]
        #expect(drafts.draft(for: try Self.item(), title: nil, on: .local, source: other, project: app.id) !== replaced)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct WorkItemStarterTests {
    private static func preview(_ kind: LinkPreviewKind = .githubIssue) -> LinkPreview {
        LinkPreview(url: "u", kind: kind, title: "Crash", fetchedAt: .now)
    }

    /// What `open` got, once it ran.
    @MainActor private final class Opened { var titles: [String?] = [] }

    @MainActor private final class Lookups {
        var now = Date(timeIntervalSince1970: 0)
        var count = 0
    }

    @Test func itOpensOnceWithGitHubsTitle() async throws {
        let starter = WorkItemStarter(clock: ManualClock()), opened = Opened(), item = try WorkItemDraftsTests.item()
        let previews = LinkPreviewCache { url in
            #expect(url.absoluteString == item.url)
            return Self.preview()
        }
        starter.start(item, pageTitle: "Page", previews: previews) { opened.titles.append($0) }
        #expect(starter.pending == item)
        starter.start(item, pageTitle: "Page", previews: previews) { opened.titles.append($0) }
        #expect(await waitFor { !opened.titles.isEmpty })
        #expect(opened.titles == ["Crash"] && starter.pending == nil)
    }

    @Test func aSlowLookupOpensWithoutATitleAfterTwoSeconds() async throws {
        let clock = ManualClock(), starter = WorkItemStarter(clock: clock), opened = Opened()
        let previews = LinkPreviewCache { _ in
            try await Task.sleep(for: .seconds(3600))
            return Self.preview()
        }
        starter.start(try WorkItemDraftsTests.item(), pageTitle: "Page", previews: previews) { opened.titles.append($0) }
        await clock.waitForSleepers()
        clock.advance(by: .milliseconds(1900))
        #expect(opened.titles.isEmpty && starter.pending != nil)
        clock.advance(by: .milliseconds(100))
        #expect(await waitFor { !opened.titles.isEmpty })
        #expect(opened.titles == [nil])
    }

    /// #1707: asked while the issue is on screen, so a click later opens at once, also once the cache forgot it.
    @Test func aTitleLookedUpBeforeOpensAtOnce() async throws {
        let starter = WorkItemStarter(clock: ManualClock()), opened = Opened(), item = try WorkItemDraftsTests.item()
        let lookups = Lookups()
        let previews = LinkPreviewCache(now: { lookups.now }, fetch: { _ in
            lookups.count += 1
            return Self.preview()
        })
        await starter.prepare(item, previews: previews)
        #expect(lookups.count == 1 && starter.pending == nil && opened.titles.isEmpty)
        lookups.now += 3600
        starter.start(item, pageTitle: nil, previews: previews) { opened.titles.append($0) }
        #expect(opened.titles == ["Crash"] && starter.pending == nil && lookups.count == 1, "in the same turn")
        starter.start(try WorkItemDraftsTests.item(43), pageTitle: nil, previews: previews) { opened.titles.append($0) }
        #expect(opened.titles.count == 1 && starter.pending != nil, "another issue is looked up")
        #expect(await waitFor { opened.titles.count == 2 })
    }

    @Test func aFailedOrNeedlessLookupBeforeChangesNothing() async throws {
        let starter = WorkItemStarter(clock: ManualClock()), opened = Opened(), item = try WorkItemDraftsTests.item()
        await starter.prepare(item, previews: LinkPreviewCache { _ in throw ProtocolError(code: .previewUnavailable, message: "gh failed") })
        starter.start(item, pageTitle: nil, previews: LinkPreviewCache { _ in Self.preview() }) { opened.titles.append($0) }
        #expect(starter.pending != nil)
        #expect(await waitFor { opened.titles == ["Crash"] })
        let gitLab = try #require(WorkItemRecognizer.item(for: "https://gitlab.com/acme/widgets/-/issues/42"))
        await starter.prepare(gitLab, previews: LinkPreviewCache { _ in
            Issue.record("its title comes from the page")
            return Self.preview()
        })
    }

    @Test func aFailedLookupOrAWebPagesOwnTitleGivesNone() async throws {
        let item = try WorkItemDraftsTests.item(), clock = ManualClock()
        let failing = LinkPreviewCache { _ in throw ProtocolError(code: .previewUnavailable, message: "gh failed") }
        #expect(await WorkItemStarter.title(of: item, pageTitle: "Page", previews: failing, clock: clock) == nil)
        let generic = LinkPreviewCache { _ in Self.preview(.generic) }
        #expect(await WorkItemStarter.title(of: item, pageTitle: "Page", previews: generic, clock: clock) == nil)
    }

    @Test func onlyTheIssuesOwnPageNamesIt() throws {
        let item = try WorkItemDraftsTests.item()
        var session = PaletteFixtures.session("s", name: "S", project: "p1")
        let tab = { (id: String, url: String) in BrowserTab(id: BrowserTabID(host: session.id.host, local: id), url: url, title: id) }
        session.browserTabs = [tab("board", "https://github.com/orgs/acme/projects/3")]
        #expect(WorkItemStarter.pageTitle(of: item, in: session) == nil)
        session.browserTabs?.append(tab("issue", item.url))
        #expect(WorkItemStarter.pageTitle(of: item, in: session) == "issue")
    }

    /// Linear and Jira (#1618): the page's title without the key and the site; one that doesn't start with the key is a
    /// board's or still loading.
    @Test(arguments: [
        ("https://x.example/browse/ENG-1", "[ENG-1] Time zones - per user - ASF Jira", "Time zones - per user"), ("https://x.example/browse/ENG-1", "[ENG-1] Crash", "Crash"),
        ("https://x.example/browse/ENG-1", "ENG-1 Crash - Jira", "Crash"), ("https://x.example/browse/ENG-1", "[ENG-12] Other - Jira", nil), ("https://x.example/browse/ENG-1", "ENG-12 Other - Jira", nil),
        ("https://x.example/browse/ENG-1", "ENG board - Jira", nil), ("https://x.example/browse/ENG-1", "Jira", nil), ("https://x.example/browse/ENG-1", "[ENG-1] - Jira", nil),
        ("https://linear.app/a/issue/ENG-1", "ENG-1 Crash - on launch", "Crash - on launch"), ("https://linear.app/a/issue/ENG-1", "ENG-1: Crash | Linear", "Crash"),
        ("https://linear.app/a/issue/ENG-1", "ENG-1 Crash – Linear", "Crash"), ("https://linear.app/a/issue/ENG-1", "Linear", nil), ("https://linear.app/a/issue/ENG-1", "ENG-1", nil),
    ] as [(String, String, String?)])
    func aKeyedTrackersTitleIsThePages(_ address: String, _ page: String, _ expected: String?) async throws {
        let item = try #require(WorkItemRecognizer.item(for: address))
        var session = PaletteFixtures.session("s", name: "S", project: "p1")
        session.browserTabs = [BrowserTab(id: BrowserTabID(host: session.id.host, local: "t"), url: address, title: page)]
        let previews = LinkPreviewCache { _ in
            Issue.record("only GitHub's title is looked up")
            return Self.preview()
        }
        let title = await WorkItemStarter.title(of: item, pageTitle: WorkItemStarter.pageTitle(of: item, in: session), previews: previews, clock: ManualClock())
        #expect(title == expected)
    }

    /// GitLab and Forejo (#1619): the page's title without the number, the repository and the site.
    @Test(arguments: [
        ("https://gitlab.com/g/p/-/issues/1", "Crash (#2) · fix (#1) · Issues · Group / p · GitLab", "Crash (#2) · fix"), ("https://gitlab.com/g/p/-/work_items/1", "Crash (#1) · Work items · g / p · Corp", "Crash"),
        ("https://gitlab.com/g/p/-/issues/1", "Crash (#12) · Issues · g / p · GitLab", nil), ("https://gitlab.com/g/p/-/issues/1", "Issues · g / p · GitLab", nil), ("https://gitlab.com/g/p/-/issues/1", " (#1) · Issues", nil),
        ("https://git.example.com/o/app/issues/1", "#1 - Crash - on launch - App - Forejo: Beyond - coding", "Crash - on launch"), ("https://git.example.com/o/app/issues/1", "#1 - Crash - o/app - Git", "Crash"),
        ("https://git.example.com/o/app/issues/1", "#1 - Crash", "Crash"), ("https://git.example.com/o/app/issues/1", "#12 - Crash - app - Git", nil), ("https://git.example.com/o/app/issues/1", "Sign In - Git", nil),
    ] as [(String, String, String?)])
    func aForgesTitleIsThePages(_ address: String, _ page: String, _ expected: String?) throws {
        var project = PaletteFixtures.project("p1", name: "App")
        project.remotes = [GitRemote(name: "origin", url: "git@git.example.com:o/app.git")]
        let item = try #require(WorkItemRecognizer.item(for: address, projects: [project]))
        var session = PaletteFixtures.session("s", name: "S", project: "p1")
        session.browserTabs = [BrowserTab(id: BrowserTabID(host: session.id.host, local: "t"), url: address, title: page)]
        #expect(WorkItemStarter.pageTitle(of: item, in: session) == expected)
    }

    /// From an old link, whose tab shows the page it leads to.
    @Test func aForgesTitleIsReadAsItsPagesAddressSays() throws {
        var project = PaletteFixtures.project("p1", name: "App")
        project.remotes = [GitRemote(name: "origin", url: "git@git.example.com:o/app.git")]
        let link = try #require(WorkItemRecognizer.item(for: "https://git.example.com/o/app/issues/1", projects: [project]))
        var session = PaletteFixtures.session("s", name: "S", project: "p1")
        session.browserTabs = [BrowserTab(
            id: BrowserTabID(host: session.id.host, local: "t"), url: "https://git.example.com/o/app/-/issues/1", title: "Crash (#1) · Issues · o / app · Corp")]
        #expect(WorkItemStarter.pageTitle(of: link, in: session) == "Crash")
    }

    @Test func aBoardTabBeforeTheIssuesOwnDoesNotHideItsTitle() throws {
        let item = try #require(WorkItemRecognizer.item(for: "https://acme.atlassian.net/browse/ENG-1"))
        var session = PaletteFixtures.session("s", name: "S", project: "p1")
        let tab = { (id: String, url: String, title: String) in BrowserTab(id: BrowserTabID(host: session.id.host, local: id), url: url, title: title) }
        session.browserTabs = [
            tab("a", "https://acme.atlassian.net/jira/software/projects/ENG/boards/1?selectedIssue=ENG-1", "ENG board - Jira"), tab("b", item.url, "[ENG-1] Crash - Jira"),
        ]
        #expect(WorkItemStarter.pageTitle(of: item, in: session) == "Crash")
    }

    @Test func cancellingOpensNothingAndAnotherIssueTakesItsPlace() async throws {
        let starter = WorkItemStarter(clock: ManualClock()), opened = Opened()
        let first = try WorkItemDraftsTests.item(1), second = try WorkItemDraftsTests.item(2)
        let previews = LinkPreviewCache { url in
            if url.absoluteString == first.url { try await Task.sleep(for: .seconds(3600)) }
            return Self.preview()
        }
        starter.start(first, pageTitle: nil, previews: previews) { _ in opened.titles.append("first") }
        starter.start(second, pageTitle: nil, previews: previews) { _ in opened.titles.append("second") }
        #expect(starter.pending == second)
        #expect(await waitFor { !opened.titles.isEmpty })
        #expect(opened.titles == ["second"])
        starter.start(first, pageTitle: nil, previews: previews) { _ in opened.titles.append("first") }
        starter.cancel()
        #expect(starter.pending == nil)
        #expect(await staysFalse(for: .milliseconds(100)) { opened.titles.count > 1 })
    }
}
