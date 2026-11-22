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
        source.projects[.local] = [F.project("p", name: "App", home: "home"), F.project("n", name: "Notes", path: "/tmp/notes")]
        source.projects[F.studio] = [F.project("q", name: "Server", host: F.studioID, path: "/Users/me/server", home: "h")]
    }

    var plugin: ProjectsPalettePlugin { ProjectsPalettePlugin(source: source, actions: actions) }

    func item(_ title: String, in context: PaletteContext = F.context()) throws -> PaletteItem {
        try #require(plugin.items(in: context).first { $0.title == title })
    }

    @Test func listsTheScopedHostsProjects() {
        #expect(plugin.items(in: F.context()).map(\.title) == ["App", "Notes"])
        #expect(plugin.items(in: F.context(scope: .host(F.studio))).map(\.title) == ["Server"])
        #expect(plugin.items(in: F.context(scope: .all)).count == 3)
    }

    @Test func homeFirstThenNewSessionSettingsAndFinder() throws {
        let app = try item("App")
        #expect(app.subtitle == "~/Code/app")
        #expect(app.actions.map(\.id) == ["open-home", "new-session", "settings", "reveal"])
        for id in ["open-home", "new-session", "settings", "reveal"] { app.run(id) }
        #expect(actions.log == ["home mac:p", "new-session mac:p local", "project-settings mac:p", "finder /Users/me/Code/app"])
    }

    /// Project settings are on the project page (#892): a project without a home has them too.
    @Test func withoutAHomeNewSessionLeadsThenSettingsAndFinder() throws {
        #expect(try item("Notes").actions.map(\.id) == ["new-session", "settings", "reveal"])
        #expect(try item("Notes").subtitle == "/tmp/notes")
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
