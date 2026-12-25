import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1581: the palette's spaces: switching, moving the window's project, and the space named in every result.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SpacesPalettePluginTests {
    typealias F = PaletteFixtures
    static let app = ProjectID(host: F.localID, local: "p")
    let source = FakePaletteSource()
    let actions = FakePaletteActions()

    init() {
        source.projects[.local] = [F.project("p", name: "App"), F.project("n", name: "Notes", path: "/tmp/notes")]
        source.sessions[.local] = [F.session("s1", name: "Fix login", project: "p", git: GitSummary(branch: "main"))]
        source.spaces[.local] = F.spaces(["p": "home", "n": "work"])
        source.projects[F.studio] = [F.project("q", name: "Server", host: F.studioID)]
    }

    private var plugin: SpacesPalettePlugin { SpacesPalettePlugin(source: source, actions: actions) }

    private func found(_ query: String, project: ProjectID? = nil) -> [String] {
        let model = PaletteModel(plugins: [plugin], context: F.context(project: project))
        model.query = query
        return model.rows.map(\.item.title)
    }

    @Test func eachSpaceIsARowThatShowsIt() throws {
        let items = plugin.items(in: F.context())
        #expect(items.map(\.title) == ["Home", "Work"])
        #expect(items.map(\.isChecked) == [true, false])
        #expect(items.map(\.shortcut) == ["⌃1", "⌃2"])
        try #require(items.last).run("show")
        #expect(actions.log == ["show-space mac:work local"])
        #expect(found("switch to space") == ["Home", "Work"])
        #expect(found("switch to work") == ["Work"])
        #expect(found("wor") == ["Work"])
    }

    @Test func otherHostsSpacesShowInTheirScopeWithoutTheWindowsShortcuts() {
        source.spaces[F.studio] = F.spaces(["q": "home"], host: F.studioID, shown: nil)
        let items = plugin.items(in: F.context(scope: .host(F.studio)))
        #expect(items.map(\.host) == [F.studio, F.studio])
        #expect(items.allSatisfy { $0.shortcut == nil && !$0.isChecked })
        #expect(plugin.items(in: F.context(scope: .all)).count == 4)
    }

    @Test func theWindowsProjectMovesToTheSpacePicked() throws {
        let move = try #require(plugin.items(in: F.context(project: Self.app)).last)
        #expect(move.title == "Move Project to Space…" && move.subtitle == "App")
        guard case .pushPage(let make)? = move.actions.first?.effect, let page = make() else { Issue.record("no page"); return }
        #expect(page.items.map(\.title) == ["Home", "Work"])
        #expect(page.items.map(\.isChecked) == [true, false])
        page.items[1].run("move")
        #expect(actions.log == ["move mac:p to mac:work local"])
        #expect(found("move project", project: Self.app) == ["Move Project to Space…"])
        #expect(found("move project").isEmpty, "the window shows no project")
    }

    /// The spaces can go down to one while the palette is up.
    @Test func aMoveWithNoSpaceLeftToPickPushesNothing() throws {
        let move = try #require(plugin.items(in: F.context(project: Self.app)).last?.actions.first)
        source.spaces[.local] = nil
        guard case .pushPage(let make) = move.effect else { Issue.record("no page"); return }
        #expect(make() == nil)
    }

    @Test func withoutSpacesThereIsNothing() {
        source.spaces[.local] = nil
        #expect(plugin.items(in: F.context(project: Self.app)).isEmpty)
        #expect(PaletteSpaces(layout: SidebarLayout(spaces: [SidebarSpace(id: SpaceID(host: F.localID, local: "main"), name: "Main")]), shown: nil) == nil)
    }

    @Test func aProjectRowNamesItsSpaceAndMoves() throws {
        let projects = ProjectsPalettePlugin(source: source, actions: actions)
        let notes = try #require(projects.items(in: F.context()).first { $0.title == "Notes" })
        #expect(notes.subtitle == "Work · /tmp/notes")
        #expect(notes.keywords.contains("Work"))
        guard case .pushPage(let make)? = notes.action("move-to-space")?.effect, let page = make() else { Issue.record("no page"); return }
        #expect(page.items.map(\.isChecked) == [false, true])
        let server = try #require(projects.items(in: F.context(scope: .host(F.studio))).first { $0.title == "Server" })
        #expect(server.action("move-to-space") == nil, "a host with one space")
    }

    @Test func aSessionRowNamesItsSpace() throws {
        let row = try #require(SessionsPalettePlugin(source: source, actions: actions).items(in: F.context()).first)
        #expect(row.subtitle == "Home · App · main")
        #expect(row.keywords.contains("Home"))
    }
}
