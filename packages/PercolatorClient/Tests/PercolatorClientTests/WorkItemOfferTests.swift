import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1617: what an issue's page or link offers, the project it starts in, its reference and its prompt setting.
@Suite(.timeLimit(.minutes(1))) struct WorkItemOfferTests {
    private static let host = HostID(rawValue: "h")

    private static func item(_ number: Int = 42) throws -> WorkItem {
        try #require(WorkItemRecognizer.item(for: "https://github.com/acme/widgets/issues/\(number)"))
    }

    private static func session(_ id: String, _ item: WorkItem?, activity: TimeInterval = 0, status: SessionStatus = .idle) -> Session {
        Session(
            id: SessionID(host: host, local: id), projectID: ProjectID(host: host, local: "p"), name: id, workspace: .root, status: status,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: activity), workItem: item)
    }

    private static func project(_ id: String, remotes: [String] = [], git: Bool = true) -> Project {
        var project = Project(id: ProjectID(host: host, local: id), name: id, path: "/\(id)", isGitRepository: git)
        project.remotes = remotes.map { GitRemote(name: "origin", url: $0) }
        return project
    }

    // MARK: Offer

    @Test func aPageOffersASessionOnlyWhileItsAddressIsAnIssue() throws {
        let tab = Self.session("tab", nil)
        let offer = { (address: String) in WorkItemOffer(WorkItemRecognizer.item(for: address), in: tab, among: [tab]) }
        let board = "https://github.com/orgs/acme/projects/3/views/1"
        #expect(offer(board) == nil)
        #expect(offer("\(board)?pane=issue&itemId=9&issue=acme%7Cwidgets%7C42") == .start(try Self.item()))
        #expect(offer(board) == nil)
        #expect(offer("https://github.com/acme/widgets/pull/42") == nil)
    }

    @Test func theMostRecentlyActiveUnarchivedSessionShows() throws {
        let item = try Self.item(), tab = Self.session("tab", nil)
        let old = Self.session("old", item, activity: 10), new = Self.session("new", item, activity: 20)
        let archived = Self.session("archived", item, activity: 30, status: .archived), other = Self.session("other", try Self.item(7), activity: 40)
        #expect(WorkItemOffer(item, in: tab, among: [new, old, archived, other]) == .show(item, new.id))
        #expect(WorkItemOffer(item, in: tab, among: [archived, other]) == .start(item), "archiving gives Start Session back")
    }

    @Test func itsOwnSessionOffersNothing() throws {
        let item = try Self.item(), own = Self.session("own", item)
        #expect(WorkItemOffer(item, in: own, among: [own, Self.session("twin", item, activity: 9)]) == nil)
        #expect(WorkItemOffer(try Self.item(7), in: own, among: [own]) == .start(try Self.item(7)))
    }

    @Test func menuTitlesNameTheIssue() throws {
        let item = try Self.item()
        let show = WorkItemOffer.show(item, SessionID(host: Self.host, local: "s"))
        #expect(WorkItemOffer.start(item).title == "Start Session" && show.title == "Show Session")
        #expect(WorkItemOffer.start(item).menuTitle == "Start Session on #42…" && show.menuTitle == "Show Session on #42")
        #expect(WorkItemOffer.start(item).symbol != show.symbol && show.item == item)
    }

    // MARK: Project

    @Test func theOneProjectWithTheRemoteIsUsed() throws {
        let match = Self.project("a", remotes: ["git@github.com:Acme/Widgets.git"]), tab = Self.project("tab", remotes: ["https://github.com/acme/other"])
        #expect(WorkItemProject.resolve(try Self.item(), tabProject: tab.id, projects: [tab, match]) == .project(match.id))
    }

    @Test func noneOrSeveralAskUnlessTheTabsOwnMatches() throws {
        let remote = ["https://github.com/acme/widgets.git"], item = try Self.item()
        let a = Self.project("a", remotes: remote), b = Self.project("b", remotes: remote), tab = Self.project("tab")
        #expect(WorkItemProject.resolve(item, tabProject: tab.id, projects: [tab]) == .choose([tab]))
        #expect(WorkItemProject.resolve(item, tabProject: tab.id, projects: [b, tab, a]) == .choose([a, b]))
        #expect(WorkItemProject.resolve(item, tabProject: b.id, projects: [b, tab, a]) == .project(b.id))
        #expect(WorkItemProject.resolve(item, tabProject: nil, projects: [a, b]) == .choose([a, b]))
    }

    /// No repository to match (#1618).
    @Test(arguments: ["https://linear.app/acme/issue/ENG-1", "https://acme.atlassian.net/browse/ENG-1"])
    func aLinearOrJiraIssueUsesTheTabsProject(_ address: String) throws {
        let item = try #require(WorkItemRecognizer.item(for: address)), tab = Self.project("tab"), other = Self.project("other")
        #expect(WorkItemProject.resolve(item, tabProject: tab.id, projects: [other, tab]) == .project(tab.id))
        #expect(WorkItemProject.resolve(item, tabProject: nil, projects: [other, tab]) == .choose([other, tab]))
        #expect(WorkItemReference.text(for: item) == "ENG-1 \(address)")
    }

    @Test func aJiraBoardShowsTheSessionStartedFromTheIssuesPage() throws {
        let page = try #require(WorkItemRecognizer.item(for: "https://acme.atlassian.net/browse/ENG-1"))
        let board = try #require(WorkItemRecognizer.item(for: "https://acme.atlassian.net/jira/software/projects/ENG/boards/1?selectedIssue=ENG-1"))
        let tab = Self.session("tab", nil), own = Self.session("own", page)
        #expect(WorkItemOffer(board, in: tab, among: [tab, own]) == .show(board, own.id))
    }

    /// The repository is cloned over ssh, at another port than its page (#1619).
    @Test(arguments: [
        ("git@gitlab.com:g/s/app.git", "https://gitlab.com/g/s/app/-/issues/1", "g/s/app"),
        ("ssh://git@git.example.com:2222/o/app.git", "https://git.example.com:3000/o/app/issues/1", "o/app"),
    ])
    func aGitLabOrForejoIssueUsesTheProjectWithItsRemote(_ remote: String, _ address: String, _ repository: String) throws {
        let match = Self.project("a", remotes: [remote]), tab = Self.project("tab"), projects = [tab, match]
        let item = try #require(WorkItemRecognizer.item(for: address, projects: projects))
        #expect(WorkItemProject.resolve(item, tabProject: tab.id, projects: projects) == .project(match.id))
        #expect(WorkItemReference.text(for: item) == "\(repository)#1 \(address)")
    }

    // MARK: Reference

    @Test func theReferenceGoesAfterWhatTheFieldHolds() throws {
        let item = try Self.item()
        let reference = "acme/widgets#42 https://github.com/acme/widgets/issues/42 "
        #expect(WorkItemReference.appended(item, to: "") == reference)
        #expect(WorkItemReference.appended(item, to: "See [Image #1]") == "See [Image #1] \(reference)")
        #expect(WorkItemReference.appended(item, to: "See\n") == "See\n\(reference)")
        #expect(WorkItemReference.menuTitle(for: item) == "Insert Reference to #42")
    }

    // MARK: Prompt setting

    private static func settings(_ entry: ProjectSettingEntry?) -> Project {
        var project = project("p")
        project.settings = ProjectSettings(entries: entry.map { [.issuePrompt: $0] } ?? [:], sharedAvailable: true)
        return project
    }

    @Test func aProjectsPromptWinsOverItsHostsAndAFolderUsesTheHosts() {
        let host = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, issuePrompt: "host")
        #expect(IssuePromptSetting.template(project: Self.settings(.init(user: .string("mine"), inherited: .string("host"))), host: host) == "mine")
        #expect(IssuePromptSetting.template(project: Self.settings(nil), host: host) == "host")
        #expect(IssuePromptSetting.template(project: nil, host: nil) == IssuePrompt.defaultTemplate)
        #expect(IssuePromptSetting(host: nil).template == nil && IssuePromptSetting(project: Self.settings(nil)).template == nil)
    }

    @Test func aBlankProjectPromptGoesBackToWhatItInherits() {
        let inherited = IssuePromptSetting(project: Self.settings(.init(inherited: .string("host"))))
        #expect(inherited.write(" \n") == nil && inherited.write("host") == nil)
        #expect(inherited.write("mine") == SettingWrite(key: .issuePrompt, user: .set(.string("mine"))))
        let own = IssuePromptSetting(project: Self.settings(.init(user: .string("mine"), inherited: .string("host"))))
        #expect(own.write("") == SettingWrite(key: .issuePrompt, user: .remove))
        let tooLong = String(repeating: "x", count: IssuePrompt.maxTemplateBytes + 1)
        #expect(own.write(tooLong)?.user == .set(.string(tooLong)), "the daemon says why it refuses it")
    }

    @Test func aBlankOrBuiltInHostPromptUnsetsTheKey() {
        #expect(IssuePromptSetting.hostValue(" ") == .unset && IssuePromptSetting.hostValue(IssuePrompt.defaultTemplate) == .unset)
        #expect(IssuePromptSetting.hostValue("x") == .string("x"))
    }
}
