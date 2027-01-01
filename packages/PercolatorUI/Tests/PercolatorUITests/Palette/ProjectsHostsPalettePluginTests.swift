import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct ProjectsPalettePluginTests {
    typealias F = PaletteFixtures
    let source = FakePaletteSource()
    let actions = FakePaletteActions()

    init() {
        source.projects[.local] = [F.project("p", name: "App"), F.project("n", name: "Notes", path: "/tmp/notes")]
        source.projects[F.studio] = [F.project("q", name: "Server", host: F.studioID, path: "/Users/me/server")]
    }

    var plugin: ProjectsPalettePlugin { ProjectsPalettePlugin(source: source, actions: actions) }

    /// The rows that are projects (not the Add Project command).
    func projectItems(in context: PaletteContext) -> [PaletteItem] { plugin.items(in: context).filter { $0.id.hasPrefix("project:") } }

    func item(_ title: String, in context: PaletteContext = F.context()) throws -> PaletteItem {
        try #require(plugin.items(in: context).first { $0.title == title })
    }

    @Test func listsTheScopedHostsProjects() {
        #expect(projectItems(in: F.context()).map(\.title) == ["App", "Notes"])
        #expect(projectItems(in: F.context(scope: .host(F.studio))).map(\.title) == ["Server"])
        #expect(projectItems(in: F.context(scope: .all)).count == 3)
    }

    /// Two hosts may report the same `HostID` (and so equal project ids): each mark names the connection it came from.
    @Test func marksCarryTheirHostWhenHostIDsCollide() {
        source.projects[.local] = [F.project("p", name: "App")]
        source.projects[F.studio] = [F.project("p", name: "App")]
        #expect(projectItems(in: F.context(scope: .all)).map(\.projectMark?.host) == [.local, F.studio])
    }

    /// #916: one Add Project row for the host in scope (never per project), pushing the browser step; with All hosts it
    /// is the window's host.
    @Test func offersAddProjectOnTheWindowsHost() throws {
        let add = try item("Add Project…")
        #expect(add.id == "projects:add" && add.section == "projects")
        #expect(add.actions.map(\.id) == ["add-project"])
        add.run("add-project")
        #expect(actions.log == ["add-project local"])
        #expect(plugin.items(in: F.context(scope: .host(F.studio))).filter { $0.title == "Add Project…" }.count == 1)
        #expect(plugin.items(in: F.context(scope: .all)).filter { $0.title == "Add Project…" }.count == 1)
        actions.log = []
        try item("Add Project…", in: F.context(scope: .host(F.studio))).run("add-project")
        #expect(actions.log == ["add-project remote:h-1"])
    }

    /// #893: no Open Home; every project offers New Session, its settings (the project page, #892), Finder and (#439)
    /// Remove Project… last, which hands over to the app's confirmation (no palette step).
    @Test func newSessionThenSettingsFinderAndRemove() throws {
        let app = try item("App")
        #expect(app.subtitle == "~/Code/app")
        #expect(app.actions.map(\.id) == ["new-session", "settings", "reveal", "remove-project"])
        #expect(app.pushed("remove-project") == nil)
        for id in ["new-session", "settings", "reveal", "remove-project"] { app.run(id) }
        #expect(actions.log == ["new-session mac:p local", "project-settings mac:p", "finder /Users/me/Code/app", "remove-project mac:p local"])
        #expect(try item("Notes").actions.map(\.id) == ["new-session", "settings", "reveal", "remove-project"])
        #expect(try item("Notes").subtitle == "/tmp/notes")
    }

    /// #1383: after Project Settings, where it applies.
    @Test func setUpProjectIsOfferedWhereItApplies() throws {
        #expect(try item("App").action("set-up-project") == nil)
        actions.canSetUp = true
        let app = try item("App")
        #expect(app.actions.map(\.id) == ["new-session", "settings", "set-up-project", "reveal", "remove-project"])
        app.run("set-up-project")
        #expect(actions.log == ["set-up mac:p local"])
    }

    @Test func aRemoteProjectIsNotRevealedInFinder() throws {
        #expect(try item("Server", in: F.context(scope: .all)).action("reveal") == nil)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct HostsPalettePluginTests {
    typealias F = PaletteFixtures
    let actions = FakePaletteActions()

    @Test func eachHostScopesThePaletteAndOpensItsSettings() throws {
        let plugin = HostsPalettePlugin(actions: actions)
        let items = plugin.items(in: F.context())
        #expect(items.map(\.title) == ["This Mac", "Studio", "All Hosts"])
        #expect(items[0].subtitle == "Searching this host")
        guard case .setHostScope(let scope)? = items[1].action("scope")?.effect else { Issue.record("no scope action"); return }
        #expect(scope == .host(F.studio))
        items[1].run("settings")
        #expect(actions.log == ["host-settings remote:h-1"])
    }

    @Test func oneHostHasNoAllHostsRow() {
        let single = PaletteContext(windowHost: .local, hosts: [PaletteHost(ref: .local, name: "This Mac")])
        #expect(HostsPalettePlugin(actions: actions).items(in: single).map(\.title) == ["This Mac"])
    }

    @Test func pickingAHostInThePaletteScopesItsOtherSections() throws {
        let source = FakePaletteSource()
        source.projects[.local] = [F.project("p", name: "App")]
        source.projects[F.studio] = [F.project("q", name: "Server", host: F.studioID)]
        let model = PaletteModel(
            plugins: [ProjectsPalettePlugin(source: source, actions: actions), HostsPalettePlugin(actions: actions)], context: F.context())
        model.query = "studio"
        #expect(model.selectedRow?.item.title == "Studio")
        model.handle(.enter)
        #expect(model.hostScope == .host(F.studio))
        model.query = "app"
        #expect(model.rows.isEmpty)
        model.query = "server"
        #expect(model.rows.map(\.item.title) == ["Server"])
    }
}
