import PercolatorClient
import Testing
@testable import PercolatorUI

/// #871: a palette opened inside a scope (⌘F).
@MainActor @Suite(.timeLimit(.minutes(1))) struct PaletteModelScopeTests {
    static let commands = PaletteSection(id: "commands", title: "Commands", order: 2)
    static let files = PaletteSection(id: "files", title: "Files", order: 1, isAsync: true)
    static let transcripts = PaletteSection(id: "transcripts", title: "In transcripts", order: 3, isAsync: true)
    let clock = ManualClock()

    func stubs() -> (StubPalettePlugin, StubPalettePlugin) {
        let other = StubPalettePlugin(id: "files", sections: [Self.commands, Self.files])
        other.instant = [PaletteItem(id: "c", title: "login", section: "commands", actions: [])]
        let transcripts = StubPalettePlugin(id: "transcripts", sections: [Self.transcripts])
        transcripts.scopes = [PaletteScope(id: "here", title: "Transcript", sections: ["transcripts"])]
        transcripts.results = [.local: [PaletteItem(id: "t", title: "a hit", section: "transcripts", actions: [])]]
        return (other, transcripts)
    }

    func model(_ plugins: [StubPalettePlugin], scope: String?) -> PaletteModel {
        PaletteModel(
            plugins: plugins, context: PaletteContext(windowHost: .local, hosts: [PaletteHost(ref: .local, name: "This Mac")]),
            clock: clock, debounce: .milliseconds(150), scope: scope)
    }

    func search(_ model: PaletteModel, _ query: String) async {
        model.query = query
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(150))
        _ = await waitFor { !model.isSearching }
    }

    @Test func itOpensInTheScopeAndAsksOnlyItsPlugins() async {
        let (other, transcripts) = stubs()
        let model = model([other, transcripts], scope: "here")
        #expect(model.scope?.id == "here")
        #expect(model.breadcrumb == ["Transcript"])
        await search(model, "login")
        #expect(model.rows.map(\.id) == ["t"])
        #expect(other.asked.isEmpty)
        #expect(transcripts.askedScopes == ["here"])
    }

    @Test func leavingTheScopeSearchesTheRoot() async {
        let (other, transcripts) = stubs()
        let model = model([other, transcripts], scope: "here")
        await search(model, "login")
        model.query = ""
        #expect(model.handle(.backspaceOnEmpty))
        #expect(model.scope == nil)
        await search(model, "login")
        #expect(other.asked == ["login@local"])
        #expect(transcripts.askedScopes == ["here", nil])
    }

    @Test func anUnknownScopeOpensTheRoot() {
        let (other, transcripts) = stubs()
        #expect(model([other, transcripts], scope: "nowhere").scope == nil)
    }
}
