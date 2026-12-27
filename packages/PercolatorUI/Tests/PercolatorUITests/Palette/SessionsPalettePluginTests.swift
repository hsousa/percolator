import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct SessionsPalettePluginTests {
    typealias F = PaletteFixtures
    let source = FakePaletteSource()
    let actions = FakePaletteActions()

    init() {
        source.projects[.local] = [F.project("p", name: "App")]
        source.sessions[.local] = [
            F.session("s1", name: "Fix login", project: "p", workspace: .worktree(path: "/wt/s1", branch: "fix-login", baseRef: "main", owned: true),
                      activity: 30, provider: .codex),
            F.session("s2", name: "Docs", project: "p", git: GitSummary(branch: "main"), activity: 20),
            F.session("old", name: "Old", project: "p", status: .archived, activity: 40),
        ]
        source.projects[F.studio] = [F.project("q", name: "Server", host: F.studioID, path: "/Users/me/server")]
        source.sessions[F.studio] = [F.session("r1", name: "Deploy", project: "q", host: F.studioID, activity: 50)]
    }

    var plugin: SessionsPalettePlugin { SessionsPalettePlugin(source: source, actions: actions) }

    func item(_ title: String, in context: PaletteContext = F.context()) throws -> PaletteItem {
        try #require(plugin.items(in: context).first { $0.title == title })
    }

    @Test func listsTheHostsLiveSessionsWithoutArchived() {
        #expect(plugin.items(in: F.context()).map(\.title) == ["Fix login", "Docs"])
    }

    /// #893: a session named after its project (a former home) is listed like any other.
    @Test func aSessionNamedAfterItsProjectIsListed() {
        source.sessions[.local] = [F.session("root", name: "App", project: "p")]
        #expect(plugin.items(in: F.context()).map(\.title) == ["App"])
    }

    /// #1634: the project's own item opens it.
    @Test func aProjectsWorkspaceIsLeftOut() {
        var project = F.project("p", name: "App")
        project.workspaceSessionID = F.session("s2", name: "Docs", project: "p").id
        source.projects[.local] = [project]
        #expect(plugin.items(in: F.context()).map(\.title) == ["Fix login"])
        #expect(plugin.emptyStateItems(in: F.context()).map(\.title) == ["Fix login"])
    }

    @Test func theRowNamesItsProjectBranchAndProviders() throws {
        let row = try item("Fix login")
        #expect(row.subtitle == "App · fix-login")
        #expect(row.keywords.contains("codex"))
        #expect(row.keywords.contains("fix-login"))
        #expect(row.host == .local)
        #expect(row.id == "session:local:mac:s1")
        #expect(try item("Docs").subtitle == "App · main")
    }

    @Test func otherHostsShowOnlyInTheirScopeOrAllHosts() {
        #expect(plugin.items(in: F.context(scope: .host(F.studio))).map(\.title) == ["Deploy"])
        #expect(plugin.items(in: F.context(scope: .all)).map(\.title) == ["Fix login", "Docs", "Deploy"])
        #expect(plugin.items(in: F.context(scope: .all)).last?.host == F.studio)
    }

    @Test func returnOpensHereAndCommandReturnInANewWindow() throws {
        let row = try item("Fix login")
        #expect(row.actions.prefix(2).map(\.id) == ["open", "open-new-window"])
        row.run("open")
        row.run("open-new-window")
        #expect(actions.log == ["open mac:s1 local", "open mac:s1 local new"])
    }

    @Test func terminalNewSessionAndCopyBranchAct() throws {
        let row = try item("Fix login")
        row.run("new-terminal")
        row.run("new-session")
        row.run("copy-branch")
        #expect(actions.log == ["terminal mac:s1", "new-session mac:p local", "copy fix-login"])
    }

    @Test func renameBuildsTheRenameStepOnTheRowsHost() throws {
        let row = try item("Fix login")
        #expect(row.action("rename")?.title == "Rename Session…")
        row.run("rename")
        #expect(actions.log == ["rename mac:s1 local"])
    }

    @Test func forkIsOfferedOnlyWhereTheHostCanForkAndPushesItsStep() throws {
        #expect(try item("Fix login").action("fork") == nil)
        actions.forkable = [source.sessions[.local]![0].id]
        let row = try item("Fix login")
        #expect(row.action("fork")?.title == "Fork Session…")
        row.run("fork")
        #expect(actions.log == ["fork mac:s1 local"])
    }

    @Test func aMissingSessionOffersNoRename() throws {
        source.sessions[.local] = [F.session("m", name: "Gone", project: "p", status: .missing)]
        #expect(try item("Gone").action("rename") == nil)
    }

    @Test func noBranchNoCopyAction() throws {
        source.sessions[.local] = [F.session("d", name: "Detached", project: "p", git: GitSummary(branch: "x", detached: true))]
        #expect(try item("Detached").action("copy-branch") == nil)
    }

    @Test func revealInFinderOnlyOnThisMac() throws {
        try item("Fix login").run("reveal")
        try item("Docs").run("reveal")
        #expect(actions.log == ["finder /wt/s1", "finder /Users/me/Code/app"])
        #expect(try item("Deploy", in: F.context(scope: .all)).action("reveal") == nil)
    }

    /// The app's own dialogs ask when work runs or changes are left (`requestArchive`): no confirm step of the palette's.
    @Test func archiveRunsDirectly() throws {
        let row = try item("Fix login")
        #expect(row.pushed("archive") == nil)
        row.run("archive")
        #expect(actions.log == ["archive mac:s1"])
    }

    /// #439: Stop Session only while an agent has a turn; it runs at once (only turns stop, never asked).
    @Test func stopOnlyWhileAnAgentWorksAndRunsDirectly() throws {
        #expect(try item("Fix login").action("stop") == nil)
        var working = F.session("w", name: "Working", project: "p")
        working.agents[0].turn = .running
        source.sessions[.local] = [working]
        let row = try item("Working")
        #expect(row.actions.map(\.id).suffix(2) == ["stop", "archive"])
        #expect(row.pushed("stop") == nil)
        row.run("stop")
        #expect(actions.log == ["stop mac:w local"])
    }

    @Test func copyPathCopiesTheSessionFolder() throws {
        try item("Fix login").run("copy-path")
        #expect(actions.log == ["copy /wt/s1"])
    }

    @Test func theEmptyStateIsTheMostRecentlyActiveButTheWindowsOwn() {
        let current = SessionID(host: F.localID, local: "s1")
        #expect(plugin.emptyStateItems(in: F.context(session: current)).map(\.title) == ["Docs"])
        let many = (0 ..< 8).map { F.session("m\($0)", name: "M\($0)", project: "p", activity: Double($0)) }
        source.sessions[.local] = many
        #expect(plugin.emptyStateItems(in: F.context()).map(\.title) == ["M7", "M6", "M5", "M4", "M3"])
    }

    @Test func recentPicksNeverBringBackTheWindowsOwnSession() {
        let current = SessionID(host: F.localID, local: "s1")
        #expect(plugin.recentItems(in: F.context(session: current)).map(\.title) == ["Docs"])
        let model = PaletteModel(plugins: [plugin], context: F.context(session: current), recents: ["session:local:mac:s1", "session:local:mac:s2"])
        #expect(model.sections.first?.rows.map(\.item.title) == ["Docs"])
    }

    @Test func idsAreQualifiedByTheHostRef() {
        // Two Macs may share a HostID: the same qualified id on two hosts stays two rows.
        source.sessions[F.studio] = [F.session("s2", name: "Docs elsewhere", project: "p")]
        let ids = plugin.items(in: F.context(scope: .all)).map(\.id)
        #expect(ids.contains("session:local:mac:s2"))
        #expect(ids.contains("session:remote:h-1:mac:s2"))
        let model = PaletteModel(plugins: [plugin], context: F.context(scope: .all))
        model.query = "docs"
        #expect(model.rows.count == 2)
    }

    @Test func aSessionWhoseProjectIsGoneStillShows() throws {
        source.projects[.local] = []
        #expect(try item("Docs").subtitle == "main")
    }

    @Test func inThePaletteTypingFindsItByBranch() {
        let model = PaletteModel(plugins: [plugin], context: F.context())
        model.query = "fix-login"
        #expect(model.selectedRow?.item.title == "Fix login")
    }
}
