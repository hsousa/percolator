import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct SettingsPalettePluginTests {
    typealias F = PaletteFixtures
    let source = FakePaletteSource()
    let actions = FakePaletteActions()
    let panes = [PaletteSettingsPane(id: "general", title: "General"), PaletteSettingsPane(id: "agents", title: "Agents", keywords: ["cli"])]

    init() {
        source.defaults[.local] = [PaletteAgentDefaults(provider: .claude, info: nil, catalog: [], current: AgentSettings(permissionMode: "plan"))]
        source.defaults[F.studio] = [PaletteAgentDefaults(provider: .claude, info: nil, catalog: [], current: AgentSettings())]
    }

    var plugin: SettingsPalettePlugin { SettingsPalettePlugin(panes: panes, source: source, actions: actions) }

    @Test func eachPaneOpensTheSettingsWindowThere() throws {
        let items = plugin.items(in: F.context())
        let agents = try #require(items.first { $0.id == "settings-pane:agents" })
        #expect(agents.title == "Agents Settings")
        #expect(agents.keywords.contains("cli"))
        agents.run("open")
        #expect(actions.log == ["settings agents"])
    }

    @Test func theScopedHostsDefaultsAreListSteps() throws {
        let items = plugin.items(in: F.context())
        #expect(items.filter { $0.id.hasPrefix("agent-default:") }.map(\.title) == ["Claude Default Model…", "Claude Default Permission Mode…"])
        let mode = try #require(items.first { $0.id == "agent-default:local:claude:permissionMode" })
        #expect(mode.host == nil, "one host: no label")
        let page = try #require(mode.pushed("choose"))
        let choices = AgentDefaultsPresentation.Choices(provider: nil, catalog: [], current: AgentSettings(permissionMode: "plan"))
        #expect(page.items.map(\.title) == ["Default (the CLI’s)"] + choices.modes.map { choices.label(.permissionMode, $0) })
        #expect(page.items.filter(\.isChecked).map(\.title) == [choices.label(.permissionMode, "plan")])
        #expect(page.items.allSatisfy { $0.symbol == nil })
        #expect(mode.subtitle == choices.label(.permissionMode, "plan"))
    }

    @Test func pickingAValueSetsTheHostDefaultAndDefaultRemovesIt() throws {
        let model = try #require(plugin.items(in: F.context()).first { $0.id == "agent-default:local:claude:model" })
        #expect(model.subtitle == "Default")
        let page = try #require(model.pushed("choose"))
        page.items[0].run("set")
        page.items[1].run("set")
        let choices = AgentDefaultsPresentation.Choices(provider: nil, catalog: [], current: AgentSettings())
        #expect(actions.log == ["default claude.model=nil local", "default claude.model=\(choices.models[0].value) local"])
    }

    @Test func unattendedModesAreNeverOffered() throws {
        let mode = try #require(plugin.items(in: F.context()).first { $0.id == "agent-default:local:claude:permissionMode" })
        let titles = try #require(mode.pushed("choose")).items.map(\.id)
        #expect(!titles.contains { $0.hasSuffix(":bypassPermissions") })
    }

    @Test func allHostsListsEachHostsDefaultsLabelled() {
        let items = plugin.items(in: F.context(scope: .all)).filter { $0.id.hasPrefix("agent-default:") }
        #expect(items.count == 4)
        #expect(items.compactMap(\.host) == [.local, .local, F.studio, F.studio])
    }

    @Test func aHostWithoutSettableDefaultsListsOnlyPanes() {
        source.defaults = [:]
        #expect(plugin.items(in: F.context()).map(\.id) == ["settings-pane:general", "settings-pane:agents"])
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct FilesPalettePluginTests {
    typealias F = PaletteFixtures
    let source = FakePaletteSource()
    let actions = FakePaletteActions()
    static let session = SessionID(host: F.localID, local: "s1")

    var plugin: FilesPalettePlugin { FilesPalettePlugin(source: source, actions: actions) }

    @Test func searchesTheWindowsSessionAndOpensOrReveals() async throws {
        source.files = ["Sources/App/Main.swift", "README.md"]
        let items = await plugin.asyncItems(matching: " main ", on: .local, in: F.context(session: Self.session))
        #expect(source.searched == ["main in mac:s1 on local"])
        #expect(items.map(\.title) == ["Main.swift", "README.md"])
        #expect(items[0].subtitle == "Sources/App")
        #expect(items[1].subtitle == nil)
        items[0].run("open")
        items[0].run("reveal")
        #expect(actions.log == ["preview Sources/App/Main.swift in mac:s1", "reveal Sources/App/Main.swift in mac:s1"])
    }

    @Test func neverAsksAnotherHostOrWithoutASession() async {
        #expect(await plugin.asyncItems(matching: "main", on: F.studio, in: F.context(session: Self.session, scope: .all)).isEmpty)
        #expect(await plugin.asyncItems(matching: "main", on: .local, in: F.context()).isEmpty)
        #expect(await plugin.asyncItems(matching: "  ", on: .local, in: F.context(session: Self.session)).isEmpty)
        #expect(source.searched.isEmpty)
    }

    @Test func aFailedSearchShowsNothing() async {
        source.files = nil
        #expect(await plugin.asyncItems(matching: "main", on: .local, in: F.context(session: Self.session)).isEmpty)
    }

    @Test func showsAtMostTwentyRows() async {
        source.files = (0 ..< 30).map { "f\($0).txt" }
        #expect(await plugin.asyncItems(matching: "f", on: .local, in: F.context(session: Self.session)).count == FilesPalettePlugin.maxRows)
    }

    @Test func aHostScopedAwayFromTheWindowsAsksNothing() async {
        let clock = ManualClock()
        let model = PaletteModel(plugins: [plugin], context: F.context(session: Self.session), clock: clock, debounce: .milliseconds(150))
        _ = model.handle(.optionTab)
        model.query = "main"
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(150))
        #expect(await waitFor { !model.isSearching })
        #expect(source.searched.isEmpty)
    }
}
