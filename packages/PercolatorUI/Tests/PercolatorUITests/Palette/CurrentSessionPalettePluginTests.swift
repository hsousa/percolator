import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct CurrentSessionPalettePluginTests {
    typealias F = PaletteFixtures
    let source = FakePaletteSource()
    let actions = FakePaletteActions()
    let current = SessionID(host: F.localID, local: "s1")

    init() {
        source.projects[.local] = [F.project("p", name: "App")]
        source.sessions[.local] = [
            F.session("s1", name: "Fix login", project: "p", workspace: .worktree(path: "/wt/s1", branch: "fix-login", baseRef: "main", owned: true)),
            F.session("old", name: "Old", project: "p", status: .archived),
        ]
    }

    var plugin: CurrentSessionPalettePlugin { CurrentSessionPalettePlugin(source: source, actions: actions) }

    func row(_ title: String) throws -> PaletteItem {
        try #require(plugin.items(in: F.context(session: current)).first { $0.title == title })
    }

    @Test func noWindowSessionOffersNothing() {
        #expect(plugin.items(in: F.context()).isEmpty)
        #expect(plugin.emptyStateItems(in: F.context()).isEmpty)
    }

    @Test func anArchivedOrGoneWindowSessionOffersNothing() {
        #expect(plugin.items(in: F.context(session: SessionID(host: F.localID, local: "old"))).isEmpty)
        #expect(plugin.items(in: F.context(session: SessionID(host: F.localID, local: "gone"))).isEmpty)
    }

    @Test func eachSessionActionIsItsOwnRowInTheSessionSection() {
        let items = plugin.items(in: F.context(session: current))
        #expect(items.map(\.title) == ["New Terminal", "New Session in Project…", "Rename Session…", "Copy Branch Name", "Copy Path", "Reveal in Finder", "Archive Session"])
        #expect(items.allSatisfy { $0.section == CurrentSessionPalettePlugin.section.id })
        #expect(Set(items.map(\.id)).count == items.count)
    }

    @Test func aSessionWithASpawnPlanOffersToEndIt() throws {
        #expect(plugin.items(in: F.context(session: current)).allSatisfy { $0.title != "End Session Plan" })
        source.sessions[.local]?[0].plan = SpawnPlan(id: "p", summary: "", items: [], requestedAt: .distantPast)
        let revoke = try row("End Session Plan")
        revoke.run("revoke-spawn-plan")
        #expect(actions.log == ["revokeSpawnPlan mac:s1"])
    }

    /// #1374: offered where the host says it applies, before the plan and archive rows.
    @Test func aSessionThatCanRunSetupOffersRunSetupAgain() throws {
        #expect(plugin.items(in: F.context(session: current)).allSatisfy { $0.title != "Run Setup Again" })
        actions.setupRunnable = [current]
        let items = plugin.items(in: F.context(session: current)).map(\.title)
        #expect(items.suffix(2) == ["Run Setup Again", "Archive Session"])
        try row("Run Setup Again").run("run-setup")
        #expect(actions.log == ["runSetup mac:s1 local"])
    }

    @Test func theEmptyStateShowsThemAllAndRecentsNone() {
        let context = F.context(session: current)
        #expect(plugin.emptyStateItems(in: context).map(\.id) == plugin.items(in: context).map(\.id))
        #expect(plugin.recentItems(in: context).isEmpty)
    }

    @Test func archiveRunsDirectlyForTheAppToConfirmWhenNeeded() throws {
        let archive = try row("Archive Session")
        #expect(archive.pushed("archive") == nil)
        archive.run("archive")
        #expect(actions.log == ["archive mac:s1"])
    }

    @Test func theOtherRowsActOnTheWindowSession() throws {
        try row("New Terminal").run("new-terminal")
        try row("Copy Branch Name").run("copy-branch")
        try row("Copy Path").run("copy-path")
        try row("Reveal in Finder").run("reveal")
        #expect(actions.log == ["terminal mac:s1", "copy fix-login", "copy /wt/s1", "finder /wt/s1"])
    }

    @Test func typingArchiveFindsItAboveTheSessionsSection() {
        let model = PaletteModel(plugins: [SessionsPalettePlugin(source: source, actions: actions), plugin], context: F.context(session: current))
        model.query = "archive"
        #expect(model.selectedRow?.item.title == "Archive Session")
        #expect(model.sections.first?.section.id == CurrentSessionPalettePlugin.section.id)
    }

    @Test func theScopeNarrowsToTheSessionSection() {
        #expect(plugin.scopes.map(\.sections) == [[CurrentSessionPalettePlugin.section.id]])
    }
}
